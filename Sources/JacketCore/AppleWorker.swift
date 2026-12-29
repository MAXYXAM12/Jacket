import Foundation

/// Core ML may terminate the process on an unsupported host. Never run its
/// analysis on the player process. Failed or cancelled jobs own no audio nodes.
public enum AppleWorker {
    private enum Failure: Error { case missing, failed(Int32), timeout }

    /// Runs JacketAnalyzer probe-lab in an isolated process group so cancellable
    /// multi-worker binaural benchmarks never crash or stall the player process.
    public static func runSpatialLab(
        job: SpatialLabJob,
        timeout: Double = 2400,
        progress: @escaping @Sendable (SpatialLabProgress) -> Void = { _ in }
    ) async throws -> SpatialLabReport {
        guard let base = Bundle.main.executableURL?.deletingLastPathComponent() else { throw Failure.missing }
        let binary = base.appendingPathComponent("JacketAnalyzer")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw Failure.missing }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("JacketSpatialLab-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let jobURL = dir.appendingPathComponent("job.json")
        let result = dir.appendingPathComponent("output")
        let progressURL = URL(fileURLWithPath: result.path + ".progress.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(job).write(to: jobURL, options: .atomic)

        let p = Process()
        p.executableURL = binary
        p.arguments = ["probe-lab", jobURL.path, result.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try p.run()
        let pid = p.processIdentifier
        func killGroup() {
            _ = Darwin.kill(-pid, SIGKILL)
            if p.isRunning { p.terminate() }
            usleep(40_000)
            _ = Darwin.kill(pid, SIGKILL)
        }
        let start = ProcessInfo.processInfo.systemUptime
        var lastProgressData: Data?
        do {
            while p.isRunning {
                try Task.checkCancellation()
                if let data = try? Data(contentsOf: progressURL), data != lastProgressData {
                    if let snap = try? JSONDecoder().decode(SpatialLabProgress.self, from: data) {
                        lastProgressData = data
                        progress(snap)
                    }
                }
                if ProcessInfo.processInfo.systemUptime - start > timeout {
                    killGroup()
                    throw Failure.timeout
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            if let data = try? Data(contentsOf: progressURL), data != lastProgressData,
               let snap = try? JSONDecoder().decode(SpatialLabProgress.self, from: data) {
                progress(snap)
            }
        } catch is CancellationError {
            killGroup()
            throw CancellationError()
        } catch {
            killGroup()
            throw error
        }
        guard p.terminationStatus == 0 else { throw Failure.failed(p.terminationStatus) }
        return try JSONDecoder().decode(SpatialLabReport.self, from: Data(contentsOf: result))
    }

    private static func run(_ args: [String], timeout: Double = 120) async throws -> Data {
        guard let base = Bundle.main.executableURL?.deletingLastPathComponent() else { throw Failure.missing }
        let binary = base.appendingPathComponent("JacketAnalyzer")
        guard FileManager.default.isExecutableFile(atPath:binary.path) else { throw Failure.missing }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:dir) }
        let result = dir.appendingPathComponent("output")
        let p = Process()
        p.executableURL = binary
        p.arguments = args + [result.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try p.run()
        let start = ProcessInfo.processInfo.systemUptime
        do {
            while p.isRunning {
                try await Task.sleep(nanoseconds:100_000_000)
                if ProcessInfo.processInfo.systemUptime-start > timeout { throw Failure.timeout }
            }
        } catch {
            if p.isRunning { p.terminate() }
            throw error
        }
        guard p.terminationStatus == 0 else { throw Failure.failed(p.terminationStatus) }
        return try Data(contentsOf:result)
    }

    // Activity curves only. Never retain PCM, failure results or stale edits.
    private struct CacheKey: Hashable {
        let url: URL, date: Date, size: Int
        init?(_ url: URL) {
            guard let values = try? URL(fileURLWithPath:url.path).resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            self.url = url.standardizedFileURL
            self.date = date
            self.size = size
        }
    }
    private actor Session {
        var cache = [(CacheKey,MusicGuidance)]()
        func lookup(_ key: CacheKey) -> MusicGuidance? {
            cache.first { $0.0 == key }?.1
        }
        func save(_ result: MusicGuidance, for key: CacheKey) {
            cache.removeAll { $0.0.url == key.url }
            cache.append((key,result))
            if cache.count > 12 { cache.removeFirst() }
        }
        var unavailable = false
        func disable() { unavailable = true }
    }
    private static let session = Session()

    public static func guidance(_ url: URL, persistToDisk: Bool = false,
                                diskCache: MusicPriorDiskCache = MusicPriorDiskCache()) async -> MusicGuidance {
        if let reason = AppleCapabilities.musicUnavailableReason { return .init(status:reason + "，沿用纯 DSP") }
        let key = CacheKey(url)
        if let key, let hit = await session.lookup(key) {
            return MusicGuidance(vocal:hit.vocal,drum:hit.drum,bass:hit.bass,status:hit.status+" · 已缓存")
        }
        if persistToDisk, let hit = diskCache.load(for: url) {
            if let key { await session.save(hit, for: key) }
            return MusicGuidance(vocal:hit.vocal,drum:hit.drum,bass:hit.bass,status:hit.status+" · 磁盘缓存")
        }
        guard await !session.unavailable else { return .init(status:"本次会话已暂停 Apple 分析，沿用纯 DSP") }
        do {
            let data = try await run(["music",url.path])
            let result = try JSONDecoder().decode(MusicGuidance.self,from:data)
            if persistToDisk, !Task.isCancelled { diskCache.store(result, for: url) }
            if let key, !Task.isCancelled, !result.vocal.isEmpty || !result.drum.isEmpty || !result.bass.isEmpty,
               key == CacheKey(url) { await session.save(result,for:key) }
            return result
        } catch {
            if case Failure.failed = error { await session.disable() }
            return .init(status:"Apple 分析未完成，已回退纯 DSP（\(error)）")
        }
    }
    public static func measureRoom(_ settings:SpatialSettings,side:Int) async -> String {
        do {
            let payload = try JSONEncoder().encode(settings).base64EncodedString()
            return String(decoding:try await run(["room",String(side),payload]),as:UTF8.self)
        } catch { return "未获得有效双耳响应（\(error)）。模型值仍可查看。" }
    }
    public static func measure() async -> String {
        do { return String(decoding:try await run(["measure"]),as:UTF8.self) }
        catch { return "测量进程未完成（\(error)），当前播放未受影响。" }
    }

    /// Isolated Apple HRTF basis scan in `JacketAnalyzer` (no output device,
    /// no playback process audio nodes). Decoding failure throws.
    public static func spatialBasis(_ job: SpatialBasisScanJob) async throws -> SpatialBasisScanReport {
        let payload = try JSONEncoder().encode(job).base64EncodedString()
        let data = try await run(["spatial-basis", payload])
        return try JSONDecoder().decode(SpatialBasisScanReport.self, from: data)
    }

    /// E2 full calibration in isolated `JacketAnalyzer` subprocess (offline
    /// manual rendering only, never touches output device or playback state).
    public static func spatialCalibration(_ job: SpatialCalibrationJob) async throws -> SpatialCalibrationReport {
        let payload = try JSONEncoder().encode(job).base64EncodedString()
        let data = try await run(["spatial-calibration", payload], timeout: job.request.quick ? 180 : 600)
        return try JSONDecoder().decode(SpatialCalibrationReport.self, from: data)
    }

    private actor ParamSession {
        var cache: [String: SpatialParameterTimeline] = [:]
        func get(_ k: String) -> SpatialParameterTimeline? { cache[k] }
        func put(_ k: String, _ v: SpatialParameterTimeline) {
            cache[k] = v
            if cache.count > 16, let first = cache.keys.first { cache.removeValue(forKey: first) }
        }
    }
    private static let paramSession = ParamSession()

    /// E8 spatial parameter timeline in isolated subprocess, with in-memory and
    /// optional on-disk cache keyed by file identity + model version. Never runs
    /// in audio callbacks; callers only invoke explicitly.
    public static func spatialParameters(for url: URL, diskDirectory: URL? = nil) async throws -> SpatialParameterTimeline {
        let std = url.standardizedFileURL
        let values = try? std.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0, mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = SpatialPredictorCache.cacheKey(filePath: std.path, size: size, mtime: mtime, modelFingerprint: "analytic-v1")
        if let hit = await paramSession.get(key) { return hit }
        if let dir = diskDirectory {
            let f = dir.appendingPathComponent("\(key).json")
            if let data = try? Data(contentsOf: f), let decoded = try? JSONDecoder().decode(SpatialParameterTimeline.self, from: data) {
                await paramSession.put(key, decoded)
                return decoded
            }
        }
        let data = try await run(["spatial-params", url.path])
        let result = try JSONDecoder().decode(SpatialParameterTimeline.self, from: data)
        await paramSession.put(key, result)
        if let dir = diskDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dir.appendingPathComponent("\(key).json"), options: .atomic)
        }
        return result
    }
}
