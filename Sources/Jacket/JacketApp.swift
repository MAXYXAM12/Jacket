import AppKit
import JacketCore
import SwiftUI
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Appearance is controlled by the user's Follow System / Light / Dark
        // setting on the SwiftUI scenes; lyrics independently use dark chrome.
        NSApp.appearance = nil

        #if DEBUG
        // Diagnostic hook: `JACKET_UI=settings` opens the settings window on
        // launch so layout can be captured without driving the menu bar.
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "settings" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
        }
        // Diagnostic: a trigger file (or `--am-prepare`) runs the whole
        // container/login preparation in a real GUI session and writes a report.
        // `open` does not forward `--args` reliably to this app, so the trigger
        // file is the entry point used for launchd-context testing.
        let supportDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jacket", isDirectory: true)
        let trigger = supportDirectory.appendingPathComponent("am-prepare.trigger")
        let jobTrigger = supportDirectory.appendingPathComponent("am-job.trigger")
        let snapshotTrigger = supportDirectory.appendingPathComponent("am-snapshot.trigger")
        let webTapTrigger = supportDirectory.appendingPathComponent("webtap.trigger")
        let webBridgeTrigger = supportDirectory.appendingPathComponent("webbridge.trigger")
        // Diagnose a blank/broken Apple Music page: report what the web view
        // actually ended up with (URL, title, load state, and the first lines of
        // visible text) instead of guessing from the UI.
        let webProbeTrigger = supportDirectory.appendingPathComponent("amweb.trigger")
        if FileManager.default.fileExists(atPath: webProbeTrigger.path) {
            try? FileManager.default.removeItem(at: webProbeTrigger)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                Task<Void, Never> { @MainActor in
                    // Prefer the live session so the snapshot shows what the
                    // window is actually displaying. It only exists after the
                    // SwiftUI scene has been built, hence the short wait.
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let session = AppleMusicSession.current ?? AppleMusicSession()
                    let view = session.webView
                    if view.window == nil {
                        let window = NSWindow(
                            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                            styleMask: [.titled, .closable, .resizable],
                            backing: .buffered,
                            defer: false
                        )
                        window.title = "Jacket AM Probe"
                        window.contentView = view
                        window.makeKeyAndOrderFront(nil)
                    }
                    session.loadIfNeeded()
                    try? await Task.sleep(nanoseconds: 1_000_000_000 * 9)
                    var report = "url=\(view.url?.absoluteString ?? "-")\n"
                    report += "title=\(view.title ?? "-")\n"
                    report += "isLoading=\(view.isLoading) progress=\(view.estimatedProgress)\n"
                    report += "isPageReady=\(session.isPageReady) pageTitle=\(session.pageTitle)\n"
                    report += "address=\(session.pageAddress) storefront=\(session.storefront)\n"
                    report += "webViewFrame=\(view.frame) window=\(view.window != nil)\n"
                    let js = """
                    document.body
                      ? 'LEN=' + document.body.innerText.length
                        + '|ROWS=' + document.querySelectorAll('.songs-list-row').length
                        + '|JACKET=' + (typeof window.__jacket)
                        + '|TEXT=' + document.body.innerText.replace(/\\s+/g, ' ').slice(0, 300)
                      : 'NOBODY'
                    """
                    var dom = "nil"
                    do {
                        dom = (try await view.evaluateJavaScript(js)) as? String ?? "nonstring"
                    } catch {
                        dom = "ERR \(error.localizedDescription)"
                    }
                    report += "dom=\(dom)\n"
                    try? report.write(
                        to: supportDirectory.appendingPathComponent("amweb.log"),
                        atomically: true,
                        encoding: .utf8
                    )
                    let config = WKSnapshotConfiguration()
                    view.takeSnapshot(with: config) { image, error in
                        var note = report
                        if let image, let tiff = image.tiffRepresentation,
                           let rep = NSBitmapImageRep(data: tiff),
                           let png = rep.representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: "/tmp/jacket-am-web.png"))
                            note += "snapshot=/tmp/jacket-am-web.png size=\(image.size)\n"
                        } else {
                            note += "snapshot-failed \(error?.localizedDescription ?? "-")\n"
                        }
                        try? note.write(
                            to: supportDirectory.appendingPathComponent("amweb.log"),
                            atomically: true,
                            encoding: .utf8
                        )
                        NSApp.terminate(nil)
                    }
                }
            }
            return
        }
        if FileManager.default.fileExists(atPath: webBridgeTrigger.path) {
            try? FileManager.default.removeItem(at: webBridgeTrigger)
            DispatchQueue.global(qos: .userInitiated).async {
                let report = WebAudioBridge.runSelfTest()
                try? report.write(
                    to: supportDirectory.appendingPathComponent("webbridge.log"),
                    atomically: true,
                    encoding: .utf8
                )
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }
        // System-audio recording permission is only granted to a bundled app,
        // so the web-audio tap can only be verified from a real GUI session.
        if FileManager.default.fileExists(atPath: webTapTrigger.path) {
            try? FileManager.default.removeItem(at: webTapTrigger)
            DispatchQueue.global(qos: .userInitiated).async {
                let report = WebAudioCapture.runSelfTest()
                try? report.write(
                    to: supportDirectory.appendingPathComponent("webtap.log"),
                    atomically: true,
                    encoding: .utf8
                )
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }
        if FileManager.default.fileExists(atPath: snapshotTrigger.path) {
            try? FileManager.default.removeItem(at: snapshotTrigger)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                Task<Void, Never> { @MainActor in
                    let runtime = AppleMusicRuntime()
                    await runtime.refresh()
                    runtime.panelTab = .environment
                    SnapshotRenderer.renderDownloadCenter(
                        runtime: runtime,
                        to: "/tmp/jacket-dc-live.png"
                    )
                    NSApp.terminate(nil)
                }
            }
            return
        }
        let wantsRuntimeDiagnostic = CommandLine.arguments.contains("--am-prepare")
            || ProcessInfo.processInfo.environment["JACKET_AM_PREPARE"] == "1"
            || FileManager.default.fileExists(atPath: trigger.path)
        if FileManager.default.fileExists(atPath: jobTrigger.path) {
            // End-to-end queue test without touching the UI: the trigger file
            // holds a URL, the app prepares the environment and runs one job.
            AppleMusicRuntime.diagnosticLogging = true
            let raw = (try? String(contentsOf: jobTrigger, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try? FileManager.default.removeItem(at: jobTrigger)
            if let url = URL(string: raw), raw.hasPrefix("http") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    Task<Void, Never> { @MainActor in
                        let runtime = AppleMusicRuntime()
                        let downloader = AppleMusicDownloadTool()
                        downloader.attach(runtime: runtime)
                        runtime.onReady = { [weak downloader] in
                            downloader?.resumeAfterEnvironmentReady()
                        }
                        downloader.enqueue(url: url, label: "diagnostic")
                        let deadline = Date().addingTimeInterval(300)
                        while Date() < deadline {
                            if !downloader.isBusy,
                               !downloader.jobs.contains(where: { $0.phase.isBusy }) {
                                break
                            }
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                        }
                        var report = "url=\(url.absoluteString)\n"
                        for job in downloader.jobs {
                            report += "phase=\(job.phase.title) label=\(job.label) progress=\(job.progress.map { String($0) } ?? "-")\n"
                            report += "--- job log ---\n" + job.log.joined(separator: "\n") + "\n"
                        }
                        report += "--- runtime ---\n" + runtime.log.joined(separator: "\n")
                        try? report.write(
                            to: supportDirectory.appendingPathComponent("am-job.log"),
                            atomically: true,
                            encoding: .utf8
                        )
                        SnapshotRenderer.renderDownloadCenter(
                            runtime: runtime,
                            downloader: downloader,
                            tab: .jobs,
                            to: "/tmp/jacket-job-live.png"
                        )
                        NSApp.terminate(nil)
                    }
                }
                return
            }
        }
        if wantsRuntimeDiagnostic {
            AppleMusicRuntime.diagnosticLogging = true
            NSLog("%@", "Jacket runtime diagnostic: \(CommandLine.arguments.joined(separator: " "))")
            try? FileManager.default.removeItem(at: trigger)
            try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try? "started \(Date())".write(
                to: supportDirectory.appendingPathComponent("am-prepare.started"),
                atomically: true,
                encoding: .utf8
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                Task { @MainActor in
                    let runtime = AppleMusicRuntime()
                    await runtime.prepare()
                    var report = "stage=\(runtime.stage) ready=\(runtime.isReady)\n"
                    report += "service=\(runtime.serviceRunning) exists=\(runtime.containerExists) running=\(runtime.containerRunning) listening=\(runtime.wrapperListening)\n"
                    report += "credentials=\(runtime.credentialsPresent) account=\(runtime.accountLabel)\n"
                    for step in runtime.steps {
                        report += "[\(step.state)] \(step.title) · \(step.detail)\n"
                    }
                    if let error = runtime.lastError { report += "error: \(error)\n" }
                    report += "--- log ---\n" + runtime.log.joined(separator: "\n")
                    try? report.write(
                        to: supportDirectory.appendingPathComponent("am-prepare.log"),
                        atomically: true,
                        encoding: .utf8
                    )
                    NSApp.terminate(nil)
                }
            }
        }
        // `JACKET_UI=snapshot` renders the settings page offscreen and quits;
        // used to review layout without screen-recording permission.
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "snapshot" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SnapshotRenderer.renderSettings(to: "/tmp/jacket-settings.png")
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "download" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SnapshotRenderer.renderDownloader(to: "/tmp/jacket-download.png")
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "downloadcenter" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SnapshotRenderer.renderDownloadCenter(to: "/tmp/jacket-downloadcenter.png")
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "shell" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                SnapshotRenderer.renderShell(to: ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_PATH"] ?? "/tmp/jacket-shell.png")
                NSApp.terminate(nil)
            }
        }
        // `JACKET_UI=nowplaying` renders just the bottom bar (volume readout).
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "nowplaying" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SnapshotRenderer.renderNowPlaying(to: "/tmp/jacket-nowplaying.png")
                NSApp.terminate(nil)
            }
        }
        // `JACKET_UI=lyrics` renders the full-window lyrics screen offscreen.
        if ProcessInfo.processInfo.environment["JACKET_UI"] == "lyrics" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SnapshotRenderer.renderLyrics(to: ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_PATH"] ?? "/tmp/jacket-lyrics.png")
                NSApp.terminate(nil)
            }
        }
        // Measurements that need the app to keep running normally (the 2x
        // chain has to be live, a track has to be playing) are driven by
        // trigger files polled at runtime instead of at launch.
        startDiagnosticWatcher(supportDirectory)
        #endif
        SettingsResizeSelfTest.scheduleIfRequested()
    }

    #if DEBUG
    // MARK: - Runtime diagnostic triggers

    private var diagnosticTimer: Timer?
    private var diagnosticBusy = false

    private func startDiagnosticWatcher(_ directory: URL) {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.pollDiagnostics(directory)
        }
        RunLoop.main.add(timer, forMode: .common)
        diagnosticTimer = timer
    }

    private func pollDiagnostics(_ directory: URL) {
        guard !diagnosticBusy else { return }
        let manager = FileManager.default

        let toneTrigger = directory.appendingPathComponent("weblf.trigger")
        if manager.fileExists(atPath: toneTrigger.path) {
            try? manager.removeItem(at: toneTrigger)
            diagnosticBusy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let report = WebAudioVerification.runTapToneTest(seconds: 3)
                try? report.write(
                    to: directory.appendingPathComponent("weblf.log"),
                    atomically: true, encoding: .utf8
                )
                DispatchQueue.main.async { self.diagnosticBusy = false }
            }
            return
        }

        let dumpTrigger = directory.appendingPathComponent("webdump.trigger")
        if manager.fileExists(atPath: dumpTrigger.path) {
            let raw = (try? String(contentsOf: dumpTrigger, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try? manager.removeItem(at: dumpTrigger)
            let seconds = max(3, min(Double(raw) ?? 15, 120))
            diagnosticBusy = true
            var log = WebAudioBridge.shared.startOutputDump(seconds: seconds) + "\n"
            DispatchQueue.global(qos: .userInitiated).async {
                // Let the device pull the armed frames before detaching.
                Thread.sleep(forTimeInterval: seconds + 1.5)
                log += WebAudioBridge.shared.finishOutputDump()
                try? log.write(
                    to: directory.appendingPathComponent("webdump.log"),
                    atomically: true, encoding: .utf8
                )
                DispatchQueue.main.async { self.diagnosticBusy = false }
            }
        }
    }

    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Diagnostics run before SwiftUI constructs the player or touches AUHAL.
@main
enum JacketLauncher {
    @MainActor static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--album-fixture" {
            _ = NSApplication.shared
            exit(SnapshotRenderer.renderAlbumGrid(to: CommandLine.arguments[2]) ? 0 : 1)
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--stage-fixture" {
            _ = NSApplication.shared
            exit(SnapshotRenderer.renderStages(to:CommandLine.arguments[2]) ? 0 : 1)
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--room-fixture" {
            _ = NSApplication.shared
            exit(SnapshotRenderer.renderRoomCharts(to: CommandLine.arguments[2]) ? 0 : 1)
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--settings-fixture" {
            _ = NSApplication.shared
            exit(SnapshotRenderer.renderSettings(to: CommandLine.arguments[2]) ? 0 : 1)
        }
        if CommandLine.arguments.dropFirst().first == "--spatial-report" {
            Task {
                let report = await AppleWorker.measure()
                print(report)
                exit(report.contains("有效测量：72/72") ? 0 : 1)
            }
            dispatchMain()
        }
        JacketApp.main()
    }
}

struct JacketApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = LibraryStore()
    @StateObject private var playback = PlaybackFacade()
    @StateObject private var appleMusic = AppleMusicSession()
    @StateObject private var appleMusicDownloader = AppleMusicDownloadTool()
    @StateObject private var appleMusicRuntime = AppleMusicRuntime()
    @AppStorage("jacket.appearance.followSystem") private var followSystemAppearance = true
    @AppStorage("jacket.appearance.dark") private var darkAppearance = false
    @AppStorage("jacket.appearance.accentHex") private var accentHex = JacketTheme.defaultAccentHex

    private var preferredAppearance: ColorScheme? {
        followSystemAppearance ? nil : (darkAppearance ? .dark : .light)
    }

    var body: some Scene {
        WindowGroup("Jacket") {
            ContentView()
                .background(SettingsSelfTestOpenTrigger())
                .modifier(SpatialExportPresentation(controller:playback.spatialExport))
                .environmentObject(library)
                .environmentObject(playback)
                .environmentObject(playback.player)
                .environmentObject(appleMusic)
                .environmentObject(appleMusicDownloader)
                .environmentObject(appleMusicRuntime)
                .frame(minWidth: 1080, minHeight: 720)
                .preferredColorScheme(preferredAppearance)
                .onAppear { playback.player.onListeningSession = { [weak store = library] event in store?.recordSession(event) } }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    playback.spatialExport.cancel()
                    playback.stop()
                    library.flushPersistence()
                    appleMusicDownloader.shutdown()
                    appleMusicRuntime.shutdown()
                    WebAudioBridge.shared.stop()
                }
                .task {
                    // Diagnostic only: `JACKET_STRESS=1` clicks through the five
                    // longest tracks to exercise cancellation and buffer reuse.
                    #if DEBUG
                    guard MemoryDiagnostics.stressEnabled else { return }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let longest = library.tracks
                        .sorted { $0.duration > $1.duration }
                        .prefix(5)
                    MemoryDiagnostics.log("stress start · \(longest.count) tracks")
                    for track in longest {
                        playback.play(track, queue: [track])
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                    }
                    MemoryDiagnostics.log("stress done")
                    #endif
                }
        }
        // Native title bar gives macOS 27 its current traffic-light treatment
        // (including the compact hover glyphs); the title itself stays hidden.
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(after: .newItem) {
                Button("添加音乐…") {
                    let urls = FilePicker.chooseSources()
                    if !urls.isEmpty {
                        Task { await library.importFiles(urls) }
                    }
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("添加音频文件…") {
                    let urls = FilePicker.chooseFiles()
                    if !urls.isEmpty {
                        Task { await library.importFiles(urls) }
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandMenu("播放") {
                Button("停止外部音频输入") { playback.player.liveInput.stop() }
                Divider()
                Button(playback.isPlaying ? "暂停" : "播放") {
                    playback.togglePlay()
                }
                .keyboardShortcut(" ", modifiers: [])
                .disabled(playback.currentTrackID == nil)

                Button("下一曲") { playback.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                    .disabled(playback.currentTrackID == nil)

                Button("上一曲") { playback.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                    .disabled(playback.currentTrackID == nil)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(playback.player)
                .environmentObject(appleMusic)
                .environmentObject(appleMusicDownloader)
                .environmentObject(appleMusicRuntime)
                .preferredColorScheme(preferredAppearance)
        }
        .windowResizability(.contentMinSize)
    }
}
