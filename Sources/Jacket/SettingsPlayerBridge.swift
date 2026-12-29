import AppKit
import JacketCore
import SwiftUI

/// Non-observing handle to AudioPlayer. Holding this reference in a SwiftUI View
/// never subscribes that view to `AudioPlayer.objectWillChange`, so button actions
/// and imperative calls never cause playback-tick driven re-renders.
final class SettingsPlayerBox {
    let player: AudioPlayer
    init(_ player: AudioPlayer) { self.player = player }
}

/// Explicit reactive projection of ONLY the AudioPlayer fields rendered inside
/// settings rows. Combined with `.equatable()`, this keeps `currentTime` (10 Hz)
/// and pose/status ticks from re-running heavy settings body trees.
struct SettingsPlayerReactive: Equatable {
    var spatialSettings: SpatialSettings
    var peakProtection: Bool
    var ceilingDb: Double
    var normalizationEnabled: Bool
    var normalizationTargetLufs: Double
    var upsamplingEnabled: Bool
    var upsamplingFactor: Int
    var srcMode: SRCMode
    var effectiveUpsamplingFactor: Int
    var designSpec: FilterDesignSpec
    var referenceHRIRName: String?
    var referenceHeadphoneName: String?
    var spatialCameraAuthorizationText: String
    var primaryAmbientAudition: PrimaryAmbientAudition
    var liveInputBusy: Bool
    var liveInputAwaitingCleanup: Bool
    var hasCurrentTrack: Bool
    var currentTrackDuration: Double?
    var currentTrackSampleRate: Double?
    var customLabelForDraft: String?
    var expectedCustomHRIROutputSampleRate: Double?
    var isLoading: Bool
    var guidanceStatus: String

    @MainActor static func make(from player: AudioPlayer, draft: SpatialSettings) -> SettingsPlayerReactive {
        SettingsPlayerReactive(
            spatialSettings: player.spatialSettings,
            peakProtection: player.peakProtection,
            ceilingDb: player.ceilingDb,
            normalizationEnabled: player.normalizationEnabled,
            normalizationTargetLufs: player.normalizationTargetLufs,
            upsamplingEnabled: player.upsamplingEnabled,
            upsamplingFactor: player.upsamplingFactor,
            srcMode: player.srcMode,
            effectiveUpsamplingFactor: player.effectiveUpsamplingFactor,
            designSpec: player.designSpec,
            referenceHRIRName: player.referenceHRIRName,
            referenceHeadphoneName: player.referenceHeadphoneName,
            spatialCameraAuthorizationText: player.spatialCameraAuthorizationText,
            primaryAmbientAudition: player.primaryAmbientAudition,
            liveInputBusy: player.liveInput.busy,
            liveInputAwaitingCleanup: player.liveInput.awaitingTapCleanup,
            hasCurrentTrack: player.currentTrack != nil,
            currentTrackDuration: player.currentTrack?.duration,
            currentTrackSampleRate: player.currentTrack?.sampleRate,
            customLabelForDraft: player.customRendererLabel(for: draft),
            expectedCustomHRIROutputSampleRate: player.expectedCustomHRIROutputSampleRate,
            isLoading: player.isLoading,
            guidanceStatus: player.guidanceStatus
        )
    }
}

private struct SettingsSnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isSettingsSnapshot: Bool {
        get { self[SettingsSnapshotModeKey.self] }
        set { self[SettingsSnapshotModeKey.self] = newValue }
    }
}

/// Uses LazyVStack during real interactive scrolling (only near-viewport cards
/// exist, so offscreen Charts/controls are never built), and eager VStack for
/// offscreen tall PNG fixtures so every row is rasterized.
struct SettingsLazyStack<Content: View>: View {
    @Environment(\.isSettingsSnapshot) private var isSnapshot
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = 14
    let content: () -> Content

    init(alignment: HorizontalAlignment = .leading, spacing: CGFloat = 14, @ViewBuilder content: @escaping () -> Content) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if isSnapshot {
            VStack(alignment: alignment, spacing: spacing, content: content)
        } else {
            LazyVStack(alignment: alignment, spacing: spacing, content: content)
        }
    }
}

final class WindowDetectNSView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

/// Enforces real NSWindow resizability on the SwiftUI `Settings` window (whose
/// default Preferences window style omits `.resizable`), and records it for
/// the opt-in environment-variable self-test hook.
struct SettingsWindowResizeEnforcer: NSViewRepresentable {
    var enabled: Bool
    static weak var configuredWindow: NSWindow?
    static var attachCount = 0

    final class Coordinator {
        weak var attachedWindow: NSWindow?
        var didApplyInitialSize = false
        var observations: [NSKeyValueObservation] = []

        deinit {
            for o in observations { o.invalidate() }
        }

        func apply(to window: NSWindow) {
            if !window.styleMask.contains(.resizable) {
                window.styleMask.insert(.resizable)
            }
            window.collectionBehavior.insert(.fullScreenPrimary)
            let minC = NSSize(width: 880, height: 540)
            if abs(window.contentMinSize.width - minC.width) > 1 || abs(window.contentMinSize.height - minC.height) > 1 {
                window.contentMinSize = minC
            }
            let maxC = NSSize(width: 10000, height: 10000)
            if window.contentMaxSize.width < maxC.width || window.contentMaxSize.height < maxC.height {
                window.contentMaxSize = maxC
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowDetectNSView {
        let view = WindowDetectNSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.autoresizingMask = [.width, .height]
        view.onWindowChange = { [weak coordinator = context.coordinator] win in
            guard let win, let coordinator else { return }
            attach(toWindow: win, coordinator: coordinator)
        }
        return view
    }

    func updateNSView(_ view: WindowDetectNSView, context: Context) {
        view.onWindowChange = { [weak coordinator = context.coordinator] win in
            guard let win, let coordinator else { return }
            attach(toWindow: win, coordinator: coordinator)
        }
        if enabled, let window = view.window {
            attach(toWindow: window, coordinator: context.coordinator)
        }
    }

    private func attach(toWindow window: NSWindow, coordinator: Coordinator) {
        guard enabled else { return }
        Self.attachCount += 1
        coordinator.apply(to: window)
        Self.configuredWindow = window
        if coordinator.attachedWindow !== window {
            for o in coordinator.observations { o.invalidate() }
            coordinator.observations = []
            coordinator.attachedWindow = window
            coordinator.observations.append(window.observe(\.styleMask, options: [.new]) { win, _ in
                coordinator.apply(to: win)
            })
            coordinator.observations.append(window.observe(\.contentMinSize, options: [.new]) { win, _ in
                coordinator.apply(to: win)
            })
            coordinator.observations.append(window.observe(\.contentMaxSize, options: [.new]) { win, _ in
                coordinator.apply(to: win)
            })
        }
        if !coordinator.didApplyInitialSize {
            coordinator.didApplyInitialSize = true
            let visible = window.screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
            let target = NSSize(width: min(1120, visible.width - 60), height: min(780, visible.height - 60))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak window] in
                guard let window else { return }
                if window.contentView?.frame.width ?? 0 < target.width - 10 || window.contentView?.frame.height ?? 0 < target.height - 10 {
                    window.setContentSize(target)
                }
            }
        }
    }
}

/// Opt-in GUI verification (`JACKET_SETTINGS_RESIZE_SELFTEST=<out.json>`), never
/// active for normal launches. Verifies real window resizing and measures how
/// many times SpatialStudioView.body re-runs during a simulated 25 Hz playback
/// `objectWillChange` storm.
enum SettingsResizeSelfTest {
    static func scheduleIfRequested() {
        guard let outPath = ProcessInfo.processInfo.environment["JACKET_SETTINGS_RESIZE_SELFTEST"], !outPath.isEmpty else { return }
        UserDefaults.standard.set("spatial", forKey: jacketSettingsPageKey)
        UserDefaults.standard.set(SpatialSettingsTier.expert.rawValue, forKey: "jacket.spatial.tier")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            SelfTestOpenBridge.shared.open?()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
            run(outPath: outPath)
        }
    }

    private static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private static func run(outPath: String) {
        func jsonPair(_ s: NSSize) -> [Double] { [Double(s.width.rounded()), Double(s.height.rounded())] }
        var report: [String: Any] = [:]
        let allWindows = NSApp.windows
        report["allWindows"] = allWindows.map { ["cls": String(describing: type(of: $0)), "title": $0.title, "visible": $0.isVisible, "mask": Int($0.styleMask.rawValue), "w": Double($0.frame.width), "h": Double($0.frame.height), "id": $0.identifier?.rawValue ?? ""] }
        report["attachCount"] = SettingsWindowResizeEnforcer.attachCount
        let candidate = SettingsWindowResizeEnforcer.configuredWindow
            ?? allWindows.first(where: { !$0.isMiniaturized && $0 !== NSApp.mainWindow && $0.styleMask.contains(.titled) && !$0.title.isEmpty })
            ?? allWindows.first(where: { $0 !== NSApp.mainWindow && $0.styleMask.contains(.titled) && $0.className.localizedCaseInsensitiveContains("setting") })
            ?? allWindows.first(where: { $0 !== NSApp.mainWindow && $0.styleMask.contains(.titled) && $0 !== NSApp.windows.first })
        guard let win = candidate else {
            report["error"] = "Settings NSWindow not found"
            if let data = try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted) {
                try? data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
            }
            exit(2)
        }

        let initialContent = win.contentView?.frame.size ?? .zero
        win.setContentSize(NSSize(width: 1360, height: 900))
        pump(0.35)
        let largeContent = win.contentView?.frame.size ?? .zero

        win.setContentSize(NSSize(width: 940, height: 620))
        pump(0.35)
        let smallContent = win.contentView?.frame.size ?? .zero

        win.setContentSize(NSSize(width: 1120, height: 780))
        pump(0.5)

        var usageBefore = rusage()
        getrusage(RUSAGE_SELF, &usageBefore)
        let cpuBefore = Double(usageBefore.ru_utime.tv_sec) * 1000 + Double(usageBefore.ru_utime.tv_usec) / 1000
            + Double(usageBefore.ru_stime.tv_sec) * 1000 + Double(usageBefore.ru_stime.tv_usec) / 1000
        let countBefore = SpatialStudioView.bodyEvalCount

        var ticks = 0
        var sendStorm = true
        let fireTimer = Timer(timeInterval: 0.04, repeats: true) { _ in
            guard sendStorm else { return }
            ticks += 1
            SelfTestTickBridge.shared.fire()
        }
        RunLoop.main.add(fireTimer, forMode: .common)
        pump(1.6)
        sendStorm = false
        fireTimer.invalidate()
        pump(0.4)

        var usageAfter = rusage()
        getrusage(RUSAGE_SELF, &usageAfter)
        let cpuAfter = Double(usageAfter.ru_utime.tv_sec) * 1000 + Double(usageAfter.ru_utime.tv_usec) / 1000
            + Double(usageAfter.ru_stime.tv_sec) * 1000 + Double(usageAfter.ru_stime.tv_usec) / 1000
        let countAfter = SpatialStudioView.bodyEvalCount

        report["windowResizableStyleMask"] = win.styleMask.contains(.resizable)
        report["styleMaskRaw"] = win.styleMask.rawValue
        report["minSize"] = jsonPair(win.minSize)
        report["maxSize"] = jsonPair(win.maxSize)
        report["contentMaxSize"] = jsonPair(win.contentMaxSize)
        report["initialContentSize"] = jsonPair(initialContent)
        report["largeContentSize"] = jsonPair(largeContent)
        report["smallContentSize"] = jsonPair(smallContent)
        report["minContentSize"] = jsonPair(win.contentMinSize)
        report["stormTicks"] = ticks
        report["studioBodyEvalsDuringStorm"] = countAfter - countBefore
        report["processCpuMsDuringStorm"] = (cpuAfter - cpuBefore).rounded()
        report["note"] = "stormTicks 是模拟 AudioPlayer 播放/电平通知的风暴次数（25 Hz 持续 1.6 秒）；studioBodyEvalsDuringStorm 为期间 SpatialStudioView.body 实际执行次数。"

        let pass = win.styleMask.contains(.resizable)
            && abs(largeContent.width - 1360) < 4 && abs(largeContent.height - 900) < 4
            && abs(smallContent.width - 940) < 4 && abs(smallContent.height - 620) < 4
        report["pass"] = pass

        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
        }
        exit(pass ? 0 : 1)
    }
}

final class SelfTestOpenBridge {
    static let shared = SelfTestOpenBridge()
    var open: (() -> Void)?
    private init() {}
}

struct SettingsSelfTestOpenTrigger: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if ProcessInfo.processInfo.environment["JACKET_SETTINGS_RESIZE_SELFTEST"] != nil {
                    SelfTestOpenBridge.shared.open = { openSettings() }
                }
            }
    }
}

/// Bridges self-test ticks to the AudioPlayer held by SettingsView.
final class SelfTestTickBridge {
    static let shared = SelfTestTickBridge()
    var onFire: (() -> Void)?
    private init() {}
    func fire() { onFire?() }
}
