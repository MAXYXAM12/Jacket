import AppKit
import Foundation
import JacketCore
import SwiftUI

/// Runs the user's own `apple-music-downloader` checkout (the workflow from
/// their blog) instead of re-implementing it: the in-page download buttons only
/// hand a URL over, and everything else — wrapper container, HiRes manifest,
/// decryption, tagging — stays in the tool they already configured.
@MainActor
final class AppleMusicDownloadTool: ObservableObject {
    enum Phase: Equatable {
        case queued
        case preparing
        case waitingForLogin
        case checking
        case running
        case finished(added: Int)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .queued, .preparing, .waitingForLogin, .checking, .running: return true
            case .finished, .failed: return false
            }
        }

        var title: String {
            switch self {
            case .queued: return "排队中"
            case .preparing: return "准备环境"
            case .waitingForLogin: return "等待登录"
            case .checking: return "准备中"
            case .running: return "下载中"
            case .finished(let added): return added > 0 ? "已加入 \(added) 首" : "已完成"
            case .failed: return "失败"
            }
        }
    }

    struct Job: Identifiable {
        let id = UUID()
        var url: URL
        var label: String
        var phase: Phase = .queued
        var log: [String] = []
        var startedAt = Date()
        var progress: Double?
        var stepText: String?
    }

    @Published private(set) var jobs: [Job] = []
    @Published private(set) var isBusy = false
    @Published var directoryPath: String {
        didSet { UserDefaults.standard.set(directoryPath, forKey: "appleMusic.toolPath") }
    }

    private weak var library: LibraryStore?
    weak var runtime: AppleMusicRuntime?
    /// Lets the web page clear its busy spinner when the queue settles.
    var onBusyChanged: ((Bool) -> Void)?
    private var cancelled: Set<UUID> = []
    private var isDraining = false

    init() {
        directoryPath = UserDefaults.standard.string(forKey: "appleMusic.toolPath")
            ?? ("~/apple-music-downloader")
    }

    // MARK: - Configuration

    var directory: URL {
        let expanded = (directoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    private var mainGo: URL { directory.appendingPathComponent("main.go") }

    var isConfigured: Bool {
        FileManager.default.fileExists(atPath: mainGo.path)
    }

    private struct ToolConfig {
        var getM3U8Port = 20020
        var decryptPort = 10020
        var saveFolders: [String] = ["AM-DL downloads"]
    }

    private func readConfig() -> ToolConfig {
        var config = ToolConfig()
        guard let text = try? String(contentsOf: directory.appendingPathComponent("config.yaml"), encoding: .utf8) else {
            return config
        }
        func value(_ key: String) -> String? {
            for line in text.split(separator: "\n") where line.hasPrefix("\(key):") {
                var raw = line.dropFirst(key.count + 1)
                raw = raw.split(separator: "#").first ?? raw
                return raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            }
            return nil
        }
        func port(from text: String?) -> Int? {
            guard let text else { return nil }
            let parts = text.split(separator: ":")
            return parts.count >= 2 ? Int(parts[1]) : Int(text)
        }
        if let port = port(from: value("get-m3u8-port")) { config.getM3U8Port = port }
        if let port = port(from: value("decrypt-m3u8-port")) { config.decryptPort = port }
        var folders: [String] = []
        for key in ["alac-save-folder", "atmos-save-folder", "aac-save-folder"] {
            if let folder = value(key), !folder.isEmpty { folders.append(folder) }
        }
        if !folders.isEmpty { config.saveFolders = folders }
        return config
    }

    var statusSummary: String? {
        guard let job = jobs.last else { return nil }
        switch job.phase {
        case .queued: return "等待下载 · \(job.label)"
        case .preparing: return "正在准备 · \(job.label)"
        case .waitingForLogin: return "等待登录 Apple ID · \(job.label)"
        case .checking: return "正在准备 · \(job.label)"
        case .running: return job.stepText.map { "\($0) · \(job.label)" } ?? "正在下载 · \(job.label)"
        case .finished(let added): return added > 0 ? "已加入 \(added) 首 · \(job.label)" : "完成 · \(job.label)"
        case .failed(let reason): return "失败 · \(reason)"
        }
    }

    func attach(library: LibraryStore) {
        self.library = library
    }

    func attach(runtime: AppleMusicRuntime) {
        self.runtime = runtime
    }

    // MARK: - Queue

    func enqueue(url: URL, label: String) {
        jobs.append(Job(url: url, label: label))
        NSLog("AMDL enqueue · %@", url.absoluteString)
        if jobs.count > 20 { jobs.removeFirst(jobs.count - 20) }
        onBusyChanged?(true)
        if !isDraining {
            Task { await drain() }
        }
    }

    /// Surfaces a failure that never became a job (e.g. a row whose track id
    /// could not be resolved).
    func reportFailure(label: String, reason: String) {
        jobs.append(Job(
            url: URL(string: "about:blank")!,
            label: label,
            phase: .failed(reason)
        ))
        runtime?.presentPanel(tab: .jobs)
        NSLog("AMDL %@ · %@", reason, label)
    }

    func cancel(_ job: Job) {
        cancelled.insert(job.id)
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            switch jobs[index].phase {
            case .running:
                currentProcess?.terminate()
            default:
                jobs[index].phase = .failed("已取消")
            }
        }
    }

    func retry(_ job: Job) {
        guard case .failed = job.phase else { return }
        enqueue(url: job.url, label: job.label)
    }

    func clearFinished() {
        jobs.removeAll { !$0.phase.isBusy }
        onBusyChanged?(jobs.contains { $0.phase.isBusy })
    }

    /// Login finished (or the environment came up): put the parked job back in
    /// the queue. The job itself never left the list, so the user does not have
    /// to click download again.
    func resumeAfterEnvironmentReady() {
        guard !isDraining else { return }
        var changed = false
        for index in jobs.indices {
            if jobs[index].phase == .waitingForLogin {
                jobs[index].phase = .queued
                jobs[index].stepText = nil
                changed = true
            }
        }
        if changed { Task { await drain() } }
    }

    private var currentProcess: Process?

    private func drain() async {
        guard !isDraining else { return }
        isDraining = true
        isBusy = true
        defer {
            isDraining = false
            isBusy = false
            // A job may have arrived while the container was being stopped.
            if jobs.contains(where: { $0.phase == .queued }) {
                Task { await drain() }
            }
        }
        while let job = jobs.first(where: { $0.phase == .queued }) {
            let keepGoing = await run(job.id)
            if !keepGoing { break }
        }
        if !jobs.contains(where: { $0.phase.isBusy }) {
            await runtime?.sleepIfIdle()
        }
    }

    private func index(of id: UUID) -> Int? {
        jobs.firstIndex { $0.id == id }
    }

    private func setPhase(_ id: UUID, _ phase: Phase) {
        guard let index = index(of: id) else { return }
        jobs[index].phase = phase
        switch phase {
        case .running:
            break
        case .queued, .preparing, .waitingForLogin, .checking:
            break
        case .finished:
            jobs[index].progress = 1
            jobs[index].stepText = nil
        case .failed:
            jobs[index].stepText = nil
        }
        onBusyChanged?(jobs.contains { $0.phase.isBusy })
        NSLog("AMDL %@ · %@", phase.title, jobs[index].url.absoluteString)
    }

    // MARK: - One job

    /// Returns false when the queue has to stop (login needed / environment
    /// unusable) so `drain` does not spin on the same job.
    private func run(_ id: UUID) async -> Bool {
        guard let start = index(of: id) else { return true }
        let job = jobs[start]
        jobs[start].startedAt = Date()
        jobs[start].progress = nil
        jobs[start].stepText = nil

        guard let runtime else {
            setPhase(id, .failed("下载环境未连接"))
            return true
        }

        if !runtime.isReady {
            setPhase(id, .preparing)
            jobs[start].stepText = "启动容器与 wrapper"
            append(id, "准备下载环境…")
            await runtime.prepare()
        }
        guard runtime.isReady else {
            let reason = runtime.lastError ?? "下载环境未就绪"
            append(id, reason)
            runtime.presentPanel(tab: .environment)
            setPhase(id, .failed(reason))
            return false
        }
        guard runtime.credentialsPresent else {
            setPhase(id, .waitingForLogin)
            jobs[start].stepText = "在「环境」里登录 Apple ID"
            append(id, "需要登录 Apple ID，登录后会自动继续这一条任务")
            runtime.presentPanel(tab: .environment)
            return false
        }

        guard isConfigured else {
            setPhase(id, .failed("找不到 \(directory.path)/main.go"))
            return true
        }

        append(id, "链接 \(job.url.absoluteString)")
        let executable: String
        let arguments: [String]
        if FileManager.default.isExecutableFile(atPath: runtime.downloaderExecutable.path) {
            executable = runtime.downloaderExecutable.path
            arguments = [job.url.absoluteString]
            append(id, "applemusic-dl \(job.url.absoluteString)")
        } else if let go = Self.locate("go") {
            executable = go
            arguments = ["run", "main.go", job.url.absoluteString]
        } else {
            setPhase(id, .failed("找不到 go 命令"))
            return true
        }

        setPhase(id, .running)

        let status = await runProcess(
            executable: executable,
            arguments: arguments,
            jobID: id
        )

        if cancelled.contains(id) {
            setPhase(id, .failed("已取消"))
            return true
        }
        if status != 0 {
            let hint = "下载器退出码 \(status)。若反复失败，请在「环境」里重新登录 Apple ID。"
            append(id, hint)
            setPhase(id, .failed(hint))
            return true
        }

        let started = jobs.first(where: { $0.id == id })?.startedAt ?? Date()
        let config = readConfig()
        let files = newFiles(since: started, config: config)
        if files.isEmpty {
            let tail = jobs.first(where: { $0.id == id })?.log.suffix(40).joined(separator: "\n") ?? ""
            let alreadyPresent = tail.localizedCaseInsensitiveContains("already exists")
            let reportedError = tail.localizedCaseInsensitiveContains("Failed to ")
                || tail.localizedCaseInsensitiveContains("Failed to get")
            if reportedError && !alreadyPresent {
                let reason = tail
                    .split(separator: "\n")
                    .last { $0.localizedCaseInsensitiveContains("Failed") }
                    .map(String.init)
                    ?? "下载器没有产出文件"
                append(id, "失败：\(reason)")
                setPhase(id, .failed("没有下载到文件 · \(reason)"))
                return true
            }
        }
        if !files.isEmpty, let library {
            if let index = index(of: id) {
                jobs[index].stepText = "正在加入曲库 \(files.count) 个文件"
            }
            await library.importFiles(files)
        }
        setPhase(id, .finished(added: files.count))
        append(id, files.isEmpty ? "没有发现新文件" : "加入曲库 \(files.count) 个文件")
        return true
    }

    private func append(_ id: UUID, _ line: String) {
        guard let index = index(of: id) else { return }
        let trimmed = line
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateProgress(for: trimmed, at: index)
        // The tool prints a progress line per chunk; keep only the newest.
        if trimmed.hasPrefix("Downloading"),
           let last = jobs[index].log.last,
           last.hasPrefix("Downloading") {
            jobs[index].log[jobs[index].log.count - 1] = trimmed
            return
        }
        jobs[index].log.append(trimmed)
        if jobs[index].log.count > 120 {
            jobs[index].log.removeFirst(jobs[index].log.count - 120)
        }
    }

    private static let trackPattern = try! NSRegularExpression(
        pattern: #"Track (\d+) of (\d+):\s*(.+)"#
    )

    private func updateProgress(for line: String, at index: Int) {
        let text = line as NSString
        guard let match = Self.trackPattern.firstMatch(
            in: line,
            range: NSRange(location: 0, length: text.length)
        ) else { return }
        let number = Int(text.substring(with: match.range(at: 1))) ?? 0
        let total = Int(text.substring(with: match.range(at: 2))) ?? 0
        guard total > 0 else { return }
        jobs[index].progress = min(1, Double(max(0, number - 1)) / Double(total))
        jobs[index].stepText = "第 \(number)/\(total) 首"
    }

    // MARK: - Process

    /// Finder launches get a minimal PATH, so Homebrew and `/usr/local/bin` have
    /// to be added explicitly or `go`/`container` are invisible.
    private static func locate(_ tool: String) -> String? {
        let paths = [
            "/opt/homebrew/bin/\(tool)",
            "/usr/local/bin/\(tool)",
            "/usr/bin/\(tool)"
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func runProcess(executable: String, arguments: [String], jobID: UUID?) async -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // The tool asks "press Enter to try again" on failure; with no stdin it
        // sees EOF instead of hanging the queue forever.
        process.standardInput = FileHandle.nullDevice
        currentProcess = process

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                for line in text.split(separator: "\n") {
                    if let jobID {
                        self?.append(jobID, String(line))
                    }
                }
            }
        }

        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                if let jobID {
                    append(jobID, "无法启动：\(error.localizedDescription)")
                }
                continuation.resume(returning: -1)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        currentProcess = nil
        return status
    }

    // MARK: - Result scanning

    private func newFiles(since date: Date, config: ToolConfig) -> [URL] {
        let fileManager = FileManager.default
        var results: [URL] = []
        let audioExtensions: Set<String> = ["m4a", "flac", "wav", "mp3", "aiff", "alac", "caf", "aac", "mp4"]
        for folder in config.saveFolders {
            let root = folder.hasPrefix("/")
                ? URL(fileURLWithPath: folder)
                : directory.appendingPathComponent(folder, isDirectory: true)
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                guard audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                if let modified = values?.contentModificationDate, modified >= date.addingTimeInterval(-3) {
                    results.append(url)
                }
            }
        }
        return results
    }

    /// The blog is explicit that the share link must be trimmed to
    /// `…/album/<id>` (or `…/song/<id>`), otherwise the tool rejects it.
    static func canonicalURL(from url: URL) -> URL? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let host = url.host, host.contains("music.apple.com"), parts.count >= 2 else { return nil }
        let storefront = parts[0]
        let kind = parts[1]
        guard kind == "album" || kind == "song" else { return url }
        let identifier = parts.last ?? ""
        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.apple.com"
        components.path = "/\(storefront)/\(kind)/\(identifier)"
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let track = items.first(where: { $0.name == "i" })?.value {
            components.queryItems = [URLQueryItem(name: "i", value: track)]
        }
        return components.url
    }

    /// Quitting the app must not leave `go run` downloading in the background.
    func shutdown() {
        currentProcess?.terminate()
        currentProcess = nil
    }

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 apple-music-downloader 目录（里面要有 main.go 和 config.yaml）"
        panel.prompt = "使用此目录"
        panel.directoryURL = directory
        if panel.runModal() == .OK, let url = panel.url {
            directoryPath = url.path
            runtime?.chooseToolDirectory(url)
        }
    }

    func revealDownloads() {
        let folder = directory.appendingPathComponent("AM-DL downloads", isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
