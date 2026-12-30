import AppKit
import JacketCore
import SwiftUI

/// Offscreen renderer used to inspect the settings layout without asking for
/// screen-recording permission. Enabled only by `JACKET_UI=snapshot`.
enum SnapshotRenderer {
    @MainActor
    @discardableResult
    static func renderSettings(to path: String) -> Bool {
        let env = ProcessInfo.processInfo.environment
        _ = NSApplication.shared
        let defaults = UserDefaults.standard

        let protectedKeys = [
            jacketSettingsPageKey,
            "jacket.spatial.tier",
            "spatial.settings.v1",
            "dsp.design.passbandEdge",
            "dsp.design.stopbandAttenuation",
            "dsp.design.passbandRipple",
            "dsp.design.method",
            "dsp.design.phase",
            "dsp.design.interpolation"
        ]
        var saved: [String: Any] = [:]
        var missing = Set<String>()
        for key in protectedKeys {
            if let value = defaults.object(forKey: key) {
                saved[key] = value
            } else {
                missing.insert(key)
            }
        }

        let player = AudioPlayer()
        let originalSpec = player.designSpec
        defer {
            player.designSpec = originalSpec
            for key in protectedKeys {
                if missing.contains(key) {
                    defaults.removeObject(forKey: key)
                } else if let value = saved[key] {
                    defaults.set(value, forKey: key)
                }
            }
            defaults.synchronize()
        }

        if let raw = env["JACKET_SNAPSHOT_METHOD"],
           let method = DesignMethod.allCases.first(where: { $0.shortName.lowercased() == raw.lowercased() }) {
            player.updateDesignSpec { $0.designMethod = method }
        }
        if let raw = env["JACKET_SNAPSHOT_PHASE"],
           let phase = PhaseResponse.allCases.first(where: { $0.rawValue.lowercased().contains(raw.lowercased()) }) {
            player.updateDesignSpec { $0.phaseResponse = phase }
        }
        let spec = player.designSpec
        let measurement = FilterDesign.verifiedKernel(
            inputRate: 44_100,
            outputRate: 88_200,
            spec: spec
        ).measurement

        let rawPage = env["JACKET_SNAPSHOT_PAGE"] ?? "home"
        let canonicalPage = SettingsNavItem.canonicalPageID(rawPage)
        defaults.set(canonicalPage, forKey: jacketSettingsPageKey)

        let anchor = env["JACKET_SNAPSHOT_ANCHOR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? SettingsNavItem.defaultAnchor(forLegacyID: rawPage)

        func tierFrom(_ raw: String?) -> SpatialSettingsTier? {
            guard let raw else { return nil }
            switch raw.lowercased() {
            case "simple", "简洁": return .simple
            case "advanced", "进阶": return .advanced
            case "expert", "专家": return .expert
            default: return nil
            }
        }

        var resolvedTier = tierFrom(env["JACKET_SNAPSHOT_TIER"])
        if resolvedTier == nil, let anchor {
            if anchor.hasPrefix("expert:") {
                resolvedTier = .expert
            } else if anchor.hasPrefix("tier:") {
                resolvedTier = tierFrom(String(anchor.dropFirst(5)))
            }
        }
        let startupTier = resolvedTier ?? .simple
        defaults.set(startupTier.rawValue, forKey: "jacket.spatial.tier")

        var initialDraft: SpatialSettings?
        if let presetPath = env["JACKET_SNAPSHOT_PRESET"], !presetPath.isEmpty {
            do {
                let bytes = try Data(contentsOf: URL(fileURLWithPath: presetPath))
                let preset = try ListeningPreset.imported(bytes, existing: [])
                initialDraft = preset.spatial
            } catch {
                FileHandle.standardError.write("snapshot preset load failed: \(error.localizedDescription)\n".data(using: .utf8)!)
            }
        }

        let fixtureLab = env["JACKET_SNAPSHOT_FIXTURE_LAB"] == "1" ? SpatialLabFixtures.makeReport(player: player) : nil
        let light = env["JACKET_SNAPSHOT_LIGHT"] == "1"
        let width = env["JACKET_SNAPSHOT_WIDTH"].flatMap(Double.init) ?? 980
        let defaultHeight: CGFloat = {
            switch canonicalPage {
            case "spatial":
                return startupTier == .expert ? 2400 : (startupTier == .advanced ? 2100 : 1750)
            case "lab":
                if anchor == "lab:audit" { return 2000 }
                if anchor == "lab:probe" { return 1600 }
                return 2650
            case "presets": return 2400
            case "output": return 1900
            case "src": return 2500
            case "live": return 1650
            case "status": return 1900
            default: return 1900
            }
        }()
        let height = env["JACKET_SNAPSHOT_HEIGHT"].flatMap(Double.init) ?? defaultHeight

        let root = SettingsView(
            initialResponse: measurement,
            snapshotHeight: height,
            snapshotWidth: width,
            initialAnchor: anchor,
            initialTier: resolvedTier,
            initialQuery: env["JACKET_SNAPSHOT_QUERY"],
            initialDraft: initialDraft,
            fixtureLabReport: fixtureLab
        )
        .environmentObject(player)
        .preferredColorScheme(light ? .light : .dark)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.backgroundColor = .windowBackgroundColor
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))

        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = hosting
        window.setContentSize(NSSize(width: width, height: height))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        for _ in 0..<18 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
        }

        defer {
            window.contentView = nil
            window.close()
        }
        let target = env["JACKET_SNAPSHOT_PATH"] ?? path
        return writePNG(of: hosting, to: target)
    }

    /// Bottom bar only, so the volume readout can be reviewed at both the
    /// default and the minimum window width.
    @MainActor
    static func renderNowPlaying(to path: String) {
        let library = LibraryStore()
        let player = AudioPlayer()
        if let raw = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_VOLUME"],
           let value = Double(raw) {
            player.volume = Float(min(1, max(0, value)))
        }
        let width = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_WIDTH"]
            .flatMap(Double.init) ?? 1320
        let root = NowPlayingBar()
            .environmentObject(library)
            .environmentObject(player)
            .preferredColorScheme(.dark)
            .background(JacketTheme.background)

        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 132)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        writePNG(of: hosting, to: path)
    }

    /// Full-window lyrics screen, for checking the vertical layout without
    /// screen-recording permission.
    @MainActor
    static func renderLyrics(to path: String) {
        let library = LibraryStore()
        let player = AudioPlayer()
        let web = AppleMusicSession()
        let width = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_WIDTH"]
            .flatMap(Double.init) ?? 1320
        let height = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_HEIGHT"]
            .flatMap(Double.init) ?? 860
        let sample = (0..<28).map { "[00:\(String(format: "%02d", $0 * 4)).00] 第 \($0 + 1) 行同步歌词 · Jacket Liquid Glass" }.joined(separator: "\n")
        let lyrics = LyricsView(
            isWeb: false,
            onClose: {},
            previewLines: ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_DEMO"] == "1" ? LyricsStore.parse(sample) : nil
        )
            .environmentObject(player)
            .environmentObject(web)
            .environmentObject(library)
        // Mirror the real app, where LyricsView is installed via `.overlay`.
        // An overlay content that does not claim the full size gets laid out
        // at its ideal height and centred — the exact "empty band on top"
        // symptom. JACKET_SNAPSHOT_OVERLAY=1 reproduces that path.
        let root: AnyView = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_OVERLAY"] == "1"
            ? AnyView(Color.black.overlay { lyrics })
            : AnyView(lyrics)
        let themed = root.preferredColorScheme(.dark)

        // JACKET_SNAPSHOT_SHELL=1 reproduces the real mounting path: the
        // lyrics view is added via `.overlay` on a NavigationSplitView, not
        // rendered as the root view. This is where the empty band appears.
        let shelled: AnyView = ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_SHELL"] == "1"
            ? AnyView(
                NavigationSplitView {
                    Text("sidebar")
                } detail: {
                    Text("detail")
                }
                .navigationSplitViewStyle(.balanced)
                .overlay { themed }
            )
            : AnyView(themed)

        let hosting = NSHostingView(rootView: shelled)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        writePNG(of: hosting, to: path)
    }

    /// Download panel on its own, for layout review without a window.
    @MainActor
    static func renderDownloader(to path: String) {
        let library = LibraryStore()
        let samples = [
            CatalogTrack(
                id: 1, title: "夜に駆ける", artist: "YOASOBI",
                album: "THE BOOK", duration: 261, genre: "J-Pop",
                artworkURL: nil, previewURL: URL(string: "https://example.com/a.m4a"),
                storeURL: URL(string: "https://music.apple.com/jp/album/1")
            ),
            CatalogTrack(
                id: 2, title: "何意味?", artist: "3xREV (feat. GUMI)",
                album: "新语言", duration: 277, genre: "电子",
                artworkURL: nil, previewURL: URL(string: "https://example.com/b.m4a"),
                storeURL: URL(string: "https://music.apple.com/cn/album/2")
            ),
            CatalogTrack(
                id: 3, title: "一 一得二", artist: "3xREV (feat. GUMI)",
                album: "新语言", duration: 206, genre: "电子",
                artworkURL: nil, previewURL: nil,
                storeURL: URL(string: "https://music.apple.com/cn/album/3")
            )
        ]
        let root = MusicDownloaderView(snapshotResults: samples)
            .environmentObject(library)
            .preferredColorScheme(.dark)
            .background(JacketTheme.background)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 1000, height: 680)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        writePNG(of: hosting, to: path)
    }

    /// Whole window shell, so the sidebar grouping can be reviewed.
    @MainActor
    static func renderShell(to path: String) {
        let library = LibraryStore()
        let playback = PlaybackFacade()
        let root = ContentView()
            .environmentObject(library)
            .environmentObject(playback)
            .environmentObject(playback.player)
            .environmentObject(AppleMusicSession())
            .environmentObject(AppleMusicDownloadTool())
            .environmentObject(AppleMusicRuntime())
            .preferredColorScheme(ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_DARK"] == "1" ? .dark : .light)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["JACKET_SNAPSHOT_DARK"] == "1" ? .darkAqua : .aqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 860)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        writePNG(of: hosting, to: path)
    }

    /// Download control room on its own, for layout review without driving the
    /// web player. `JACKET_AM_TAB=jobs` opens the other tab.
    @MainActor
    static func renderDownloadCenter(
        runtime: AppleMusicRuntime? = nil,
        downloader: AppleMusicDownloadTool? = nil,
        tab: AppleMusicRuntime.PanelTab? = nil,
        to path: String
    ) {
        let runtime = runtime ?? AppleMusicRuntime()
        runtime.panelTab = tab
            ?? (ProcessInfo.processInfo.environment["JACKET_AM_TAB"] == "jobs" ? .jobs : .environment)
        let root = DownloadCenterSheet(
            downloader: downloader ?? AppleMusicDownloadTool(),
            runtime: runtime
        )
        .preferredColorScheme(.dark)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 486, height: 636)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        writePNG(of: hosting, to: path)
    }

    @MainActor
    @discardableResult
    private static func writePNG(of hosting: NSView, to path: String) -> Bool {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            NSLog("snapshot: cannot allocate bitmap")
            return false
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            NSLog("snapshot: cannot encode png")
            return false
        }
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            NSLog("snapshot written to \(path)")
            return FileManager.default.fileExists(atPath: path)
        } catch {
            NSLog("snapshot write failed: \(error)")
            return false
        }
    }
}

extension SnapshotRenderer {
    // Deterministic fixture without the audio engine or user library.
    @MainActor static func renderAlbumGrid(to path: String) -> Bool {
        let solo = Track(path: "/solo", title: "Solo", artist: "Ada", album: "Solo", format: "wav")
        let guest = Track(path: "/guest", title: "Guest", artist: "ADA", album: "Live",
                          albumArtist: "Ensemble", format: "wav")
        let other = Track(path: "/other", title: "Other", artist: "Adams", album: "Live",
                          albumArtist: "Ensemble", format: "wav")
        let fixture = [solo, guest, other]
        guard artistGroup(named: "Ada", in: fixture)?.tracks.map(\.id) == [guest.id, solo.id],
              artistGroup(named: "Ensemble", in: fixture)?.tracks.count == 2,
              artistGroup(named: "Missing", in: fixture) == nil else { return false }
        func art(_ w: Int, _ h: Int) -> Data? {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            for x in 0..<w {
                for y in 0..<h { rep.setColor(NSColor(deviceRed: 0.2, green: 0.59, blue: 0.7, alpha: 1), atX: x, y: y) }
            }
            return rep.representation(using: .png, properties: [:])
        }
        let titles = ["短标题", "A much longer album title that continues to the second line", "没有封面", "中文与 English 混排 · 第二卷"]
        let images = [art(50,100),art(120,55),nil,art(90,90)]
        let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum:175, maximum:220),
            spacing:22, alignment:.topLeading)], spacing:24) {
            ForEach(0..<4, id:\.self) { i in
                VStack(alignment: .leading, spacing: AlbumTile.artistSpacing) {
                    AlbumTile(title: titles[i], artwork: images[i], hovering: i == 3)
                    Text("Jacket").font(.system(size: 12)).foregroundStyle(JacketTheme.secondaryText)
                }
            }
        }
        .frame(width: 838).padding(24).background(Color.white).preferredColorScheme(.light)
        let renderer = ImageRenderer(content:grid)
        guard let cg = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage:cg).representation(using:.png, properties:[:])
        else { return false }
        do { try data.write(to:URL(fileURLWithPath:path), options:.withoutOverwriting); return true }
        catch { print(error); return false }
    }
}

extension SnapshotRenderer {
    /// Offscreen room chart fixture. No playback engine, camera or library.
    @MainActor static func renderStages(to path:String) -> Bool {
        var s = SpatialSettings.adaptiveReference
        s.next.room = .calibrated; s.next.adaptiveRoom = true; s.next.lateEnabled = true
        s.next.fdnEnabled = true; s.next.ambient = .diffuse
        s.sideAzimuthDeg = 45; s.chooseFront(.center)
        let content = VStack(alignment:.leading,spacing:12) {
            Label("声源俯视图",systemImage:"scope").font(.headline)
            SpatialStage(settings:s)
            Divider()
            Label("M/S 分频示例",systemImage:"slider.horizontal.3").font(.headline)
            SideResponsePreview(settings: SpatialSettings())
        }.padding(20).frame(width:580).background(Color(nsColor:.windowBackgroundColor)).preferredColorScheme(.dark)
        let renderer = ImageRenderer(content:content)
        renderer.scale = 2
        guard let cg = renderer.cgImage, let data = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else { return false }
        do { try data.write(to:URL(fileURLWithPath:path),options:.withoutOverwriting); return true }
        catch { return false }
    }
    @MainActor static func renderRoomCharts(to path: String) -> Bool {
        var s = SpatialSettings()
        s.enabled = true; s.layout = .directStereo; s.erEnabled = true
        s.next.room = .calibrated; s.lateRt60Seconds = 1.2; s.lateDampingHz = 4000; s.sideReverbBlend = 0.3
        guard let measurement = SpatialRoomProcessor.measureLateDecay(settings: s) else { return false }
        let content = VStack(alignment: .leading, spacing: 14) {
            Text("房间声学 · 分频镜像晚混响").font(.headline)
            EarlyReflectionPreview(settings: s)
            RoomDecayCharts(measurement: measurement)
        }.padding(20).frame(width: 560).background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(.dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let cg = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting); return true }
        catch { print(error); return false }
    }
}
