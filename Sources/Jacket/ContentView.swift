import AppKit
import ImageIO
import JacketCore
import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable {
    case home = "首页"
    case albums = "专辑"
    case artists = "艺术家"
    case tracks = "曲目"
    case folders = "文件夹"
    case favorites = "收藏"
    case appleMusic = "Apple Music"
    case download = "下载"

    /// The sidebar has two blocks: the local library and the streaming
    /// add-ons, each with its own small caption.
    enum Group { case library, streaming }

    var group: Group {
        switch self {
        case .appleMusic, .download: return .streaming
        default: return .library
        }
    }

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "house"
        case .albums: return "square.stack"
        case .artists: return "person.2"
        case .tracks: return "music.note.list"
        case .folders: return "folder"
        case .favorites: return "heart"
        case .appleMusic: return "music.note.tv"
        case .download: return "arrow.down.circle"
        }
    }
}

private enum LibraryDetail {
    case album(AlbumGroup)
    case artist(ArtistGroup)

    var album: AlbumGroup? {
        if case let .album(value) = self { return value }
        return nil
    }
    var artist: ArtistGroup? {
        if case let .artist(value) = self { return value }
        return nil
    }
    var title: String { album == nil ? "艺术家" : "专辑" }
}

struct ContentView: View {
    // Deliberately only the library store is observed here. AudioPlayer
    // publishes currentTime many times a second, and AppleMusicSession
    // publishes web playback progress; observing either at this level made
    // every scroll view and button in the window re-evaluate continuously.
    @EnvironmentObject private var library: LibraryStore
    @ViewState private var droppingMusic = false
    @ViewState private var appleMusicMounted = false
    @ViewState private var selection: LibrarySection = ContentView.initialSection
    @ViewState private var searchText = ""
    @ViewState private var selectedTrack: Track?
    @ViewState private var details: [LibraryDetail] = []
    private var albumVisible: Bool { details.last?.album != nil }
    private var artistVisible: Bool { details.last?.artist != nil }
    private var backTitle: String {
        "返回" + (details.dropLast().last?.title ?? selection.rawValue)
    }
    @ViewState private var mountedSections: Set<LibrarySection> = [.home]
    @ViewState private var columnVisibility: NavigationSplitViewVisibility = .all
    @ViewState private var showsLyrics = ProcessInfo.processInfo.environment["JACKET_FORCE_LYRICS"] == "1"
    @ViewState private var lyricsIsWeb = false

    private var filteredTracks: [Track] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
                || $0.album.localizedCaseInsensitiveContains(query)
                || $0.albumArtist.localizedCaseInsensitiveContains(query)
                || $0.folderPath.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                selection: $selection,
                searchText: $searchText
            )
        } detail: {
            VStack(spacing: 0) {
                if selection.group == .library, selection != .home, !albumVisible, !artistVisible {
                    DetailHeader(
                        section: selection,
                        trackCount: filteredTracks.count,
                        importFolder: importFolder,
                        rescanLibrary: { Task { await library.rescanFolders() } }
                    )
                }

                ZStack {
                    // Keep visited sections and the preceding detail mounted for back navigation.
                    ZStack {
                        JacketBackdrop()
                        ForEach(LibrarySection.allCases.filter { mountedSections.contains($0) }) { section in
                            page(for: section)
                                .opacity(isPageVisible(section) ? 1 : 0)
                                .allowsHitTesting(isPageVisible(section))
                                .accessibilityHidden(!isPageVisible(section))
                        }
                    }
                    .opacity(albumVisible || artistVisible ? 0 : 1)
                    .allowsHitTesting(!albumVisible && !artistVisible)

                    if let album = details.suffix(2).compactMap(\.album).last {
                        AlbumPageView(
                            album: album,
                            backTitle: backTitle,
                            onBack: goBack,
                            openArtist: openArtistFromLibrary,
                            showTrack: { selectedTrack = $0 }
                        )
                        .id(album.id)
                        .opacity(albumVisible ? 1 : 0)
                        .disabled(!albumVisible)
                        .allowsHitTesting(albumVisible)
                        .accessibilityHidden(!albumVisible)
                    }
                    if let artist = details.suffix(2).compactMap(\.artist).last {
                        ArtistPageView(
                            artist: artist,
                            backTitle: backTitle,
                            onBack: goBack,
                            openAlbum: openAlbumFromLibrary,
                            showTrack: { selectedTrack = $0 }
                        )
                        .id(artist.id)
                        .opacity(artistVisible ? 1 : 0)
                        .disabled(!artistVisible)
                        .allowsHitTesting(artistVisible)
                        .accessibilityHidden(!artistVisible)
                    }

                    // Mounted above the library pages as well: opening an album
                    // must not tear the web view (and its audio) out of the window.
                    if appleMusicMounted {
                        AppleMusicPane()
                            .opacity(selection == .appleMusic ? 1 : 0)
                            .allowsHitTesting(selection == .appleMusic)
                            .accessibilityHidden(selection != .appleMusic)
                    }
                }
                .overlay(alignment: .bottom) {
                    // Float above scrollable content. The material must sample
                    // artwork and rows underneath, never a separate solid pane.
                    NowPlayingBar(section: selection, onOpenLyrics: { isWeb in
                        lyricsIsWeb = isWeb
                        withAnimation(.easeInOut(duration: 0.22)) { showsLyrics = true }
                    })
                    .frame(maxWidth: 900)
                    .padding(.horizontal, 36)
                    .padding(.bottom, 16)
                }
                .onAppear {
                    if selection == .appleMusic { appleMusicMounted = true }
                    mountedSections.insert(selection)
                }
                .onChange(of: selection) { _, newValue in
                    if newValue == .appleMusic { appleMusicMounted = true }
                    mountedSections.insert(newValue)
                }

                PlaybackMutexObserver()
                RuntimeAttachmentObserver()
            }
        }
        .overlay {
            if droppingMusic {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(JacketTheme.accent, style: StrokeStyle(lineWidth: 3, dash: [9, 5]))
                    .background(JacketTheme.accent.opacity(0.08))
                    .overlay { Label("松开以添加到曲库", systemImage: "plus.circle.fill").padding().background(.regularMaterial, in: Capsule()) }
                    .padding(10).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await library.importFiles(files) }
            return true
        } isTargeted: { droppingMusic = $0 }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle("")
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: columnVisibility)
        .onAppear {
            configureWindowChrome()
            library.startAutoRescan()
        }
        .onChange(of: selection) { _, _ in
            details.removeAll()
        }
        .background(JacketBackdrop())
        .tint(JacketTheme.accent)
        .overlay {
            LyricsCover(isPresented: showsLyrics, isWeb: lyricsIsWeb, onClose: {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showsLyrics = false
                }
            })
        }
        .animation(.easeInOut(duration: 0.22), value: showsLyrics)
        .sheet(item: $selectedTrack) { track in
            TrackDetailView(track: track)
                .environmentObject(library)
        }
        .alert("曲库提示", isPresented: libraryErrorPresented) {
            Button("好") { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private func configureWindowChrome() {
        // SwiftUI may re-apply the WindowGroup title after first appearance,
        // so re-assert the hidden title once the window has settled.
        for delay in [0.05, 0.35, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let window = NSApp.keyWindow
                    ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
                guard let window else { return }
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.styleMask.insert(.fullSizeContentView)
                window.isMovableByWindowBackground = true
                window.toolbarStyle = .unifiedCompact
            }
        }
    }

    private func isPageVisible(_ section: LibrarySection) -> Bool {
        section == selection && !albumVisible && !artistVisible
    }

    @ViewBuilder
    private func page(for section: LibrarySection) -> some View {
        if section.group == .library, !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, filteredTracks.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            switch section {
            case .home:
                HomeView(
                    tracks: filteredTracks,
                    importFolder: importFolder,
                    openAlbum: openAlbumFromLibrary,
                    openArtist: openArtistFromLibrary,
                    navigate: { selection = $0 },
                    showTrack: { selectedTrack = $0 }
                )
            case .albums:
                AlbumsView(
                    tracks: filteredTracks,
                    importFolder: importFolder,
                    openAlbum: openAlbumFromLibrary,
                    openArtist: openArtistFromLibrary
                )
            case .artists:
                ArtistsView(tracks: filteredTracks, openArtist: openArtistFromLibrary)
            case .tracks:
                TrackCollectionView(
                    title: "全部曲目",
                    subtitle: "\(filteredTracks.count) 首曲目",
                    tracks: filteredTracks,
                    importFolder: importFolder,
                    showTrack: { selectedTrack = $0 }
                )
            case .folders:
                FoldersView(tracks: filteredTracks, showTrack: { selectedTrack = $0 })
            case .favorites:
                TrackCollectionView(
                    title: "我的收藏",
                    subtitle: "值得反复聆听的曲目",
                    tracks: filteredTracks.filter(\.isFavorite),
                    importFolder: importFolder,
                    showTrack: { selectedTrack = $0 }
                )
            case .appleMusic:
                // The Apple Music pane is mounted outside this switch so its web
                // view (and whatever it is playing) survives section changes.
                Color.clear
            case .download:
                MusicDownloaderView()
            }
        }
    }

    /// Diagnostic entry point: `JACKET_SECTION=appleMusic` opens straight on the
    /// streaming pane so its layout can be reviewed without driving the sidebar.
    static var initialSection: LibrarySection {
        switch ProcessInfo.processInfo.environment["JACKET_SECTION"] {
        case "appleMusic": return .appleMusic
        case "download": return .download
        case let raw?:
            return LibrarySection.allCases.first { $0.rawValue == raw } ?? .home
        default: return .home
        }
    }

    private var libraryErrorPresented: Binding<Bool> {
        Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )
    }

    private func openAlbumFromLibrary(_ album: AlbumGroup) {
        if details.dropLast().last?.album?.id == album.id { goBack() }
        else { details.append(.album(album)) }
    }

    private func openArtistFromLibrary(_ artist: ArtistGroup) {
        if details.dropLast().last?.artist?.id == artist.id { goBack() }
        else { details.append(.artist(artist)) }
    }

    private func goBack() {
        if !details.isEmpty { details.removeLast() }
    }

    private func importFolder() {
        let urls = FilePicker.chooseSources()
        guard !urls.isEmpty else { return }
        Task { await library.importFiles(urls) }
    }
}

private struct SidebarView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openSettings) private var openSettings
    @Binding var selection: LibrarySection
    @Binding var searchText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                AppIconBadge()
                    .frame(width: 40, height: 40)
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Jacket")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("For Mac Headphone Jack")
                        .font(.system(size: 8, weight: .medium))
                        .tracking(0.5)
                        .foregroundStyle(JacketTheme.secondaryText)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(JacketTheme.secondaryText)
                TextField("搜索曲库", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(JacketTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .glassCard(cornerRadius: 10)
            .padding(.horizontal, 14)
            .padding(.top, 25)

            // Keep Settings and device information reachable at minimum window height.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sectionGroup(
                        title: "音乐库",
                        sections: LibrarySection.allCases.filter { $0.group == .library },
                        topPadding: 26
                    )

                    sectionGroup(
                        title: "流媒体",
                        sections: LibrarySection.allCases.filter { $0.group == .streaming },
                        topPadding: 20
                    )
                }
                .padding(.bottom, 6)
            }
            .scrollBounceBehavior(.basedOnSize)

            SidebarRow(title: "设置", icon: "gearshape", selected: false) { openSettings() }
                .help("设置（⌘,）")
                .padding(.bottom, 8)

            if let status = library.statusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(2)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }

            OutputStatusView()
                .padding(12)
        }
        .background(.thinMaterial)
        .background(JacketTheme.background.opacity(0.34))
        .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 270)
    }
}

private extension SidebarView {
    @ViewBuilder
    func sectionGroup(
        title: String,
        sections: [LibrarySection],
        topPadding: CGFloat
    ) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(JacketTheme.tertiaryText)
            .padding(.leading, 22)
            .padding(.top, topPadding)
            .padding(.bottom, 8)

        VStack(spacing: 3) {
            ForEach(sections) { section in
                SidebarRow(title: section.rawValue, icon: section.icon, selected: selection == section) {
                    selection = section
                }
            }
        }
    }
}

private struct SidebarRow: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer()
            }
            .foregroundStyle(
                selected
                    ? Color.primary
                    : (hovering ? Color.primary.opacity(0.90) : JacketTheme.secondaryText)
            )
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        selected
                            ? Color.primary.opacity(0.075)
                            : (hovering ? Color.primary.opacity(0.04) : Color.clear)
                    )
            }
            .overlay {
                if hovering && !selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.10), lineWidth: 0.7)
                }
            }
            .scaleEffect(hovering ? 1.012 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .buttonStyle(.plain)
        .handCursor()
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .padding(.horizontal, 9)
    }
}

struct AppIconBadge: View {
    /// Uses the real bundled app icon (same artwork as the Dock / Finder),
    /// cropped out of the transparent macOS icon margin so it fills the badge.
    private static let icon: NSImage = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSApp.applicationIconImage ?? NSImage()
        }
        for index in 0..<CGImageSourceGetCount(source) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  properties[kCGImagePropertyPixelWidth] as? Int == 256,
                  let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let bounds = CGRect(x: 25, y: 25, width: 206, height: 206)
            if let crop = image.cropping(to: bounds) {
                return NSImage(cgImage: crop, size: bounds.size)
            }
        }
        return NSImage(contentsOf: url) ?? NSImage()
    }()

    var body: some View {
        Image(nsImage: Self.icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(.white.opacity(0.30), lineWidth: 0.7)
            }
    }
}

private struct OutputStatusView: View {
    @EnvironmentObject private var player: AudioPlayer

    @EnvironmentObject private var web: AppleMusicSession

    @ObservedObject private var bridge = WebAudioBridge.shared
    private var webPlaying: Bool { web.isPlaying && !player.isPlaying }

    private var mode: String {
        let spatial = player.spatialSettings
        guard spatial.enabled else { return "立体声" }
        switch spatial.layout {
        case .adaptive: return "自适应 P/A"
        case .crossfeed: return "Crossfeed"
        case .stereoMonitor, .speakerNatural: return "虚拟双音箱"
        default: return spatial.layout.title
        }
    }

    private var source: String {
        guard let track = player.currentTrack else { return "等待播放" }
        var fields = [track.format.uppercased()]
        if let bits = track.bitDepth, bits > 0 { fields.append("\(bits) bit") }
        let rate = player.sourceSampleRate > 0 ? player.sourceSampleRate : track.sampleRate
        if rate > 0 { fields.append(Self.rate(rate)) }
        return fields.joined(separator: " · ")
    }

    private static func rate(_ hz: Double) -> String {
        (hz.truncatingRemainder(dividingBy: 1000) == 0
            ? String(format: "%.0f", hz / 1000)
            : String(format: "%.1f", hz / 1000)) + " kHz"
    }

    var body: some View {
        let device = player.outputDevice
        let mismatch = !webPlaying && player.hasActiveEngineRate && !player.isLoading
            && device.sampleRate > 0 && !player.deviceRateMatchesEngine
        VStack(alignment: .leading, spacing: 6) {
            if webPlaying {
                Label("Apple Music", systemImage: "music.note")
                Text(bridge.summary).foregroundStyle(JacketTheme.secondaryText)
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(mismatch ? Color.orange : (device.isHogOwnedByThisProcess ? .green : .secondary))
                        .frame(width: 6, height: 6)
                    Text(device.isHogOwnedByThisProcess ? "独占输出" : "未独占")
                    Spacer(minLength: 2)
                    if device.sampleRate > 0 {
                        Text(Self.rate(device.sampleRate))
                            .monospacedDigit()
                            .foregroundStyle(mismatch ? .orange : JacketTheme.accent)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                Text(device.name).truncationMode(.middle)
                Text(source).foregroundStyle(JacketTheme.secondaryText)
                if mismatch {
                    Label("引擎 " + Self.rate(player.playbackSampleRate) + " · 时钟不匹配",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if player.isLoading {
                    Text(player.preparationStage.isEmpty ? "正在准备…" : player.preparationStage)
                } else if player.currentTrack != nil {
                    Label(mode, systemImage: player.spatialSettings.enabled ? "waveform" : "hifispeaker.2")
                        .foregroundStyle(JacketTheme.secondaryText)
                }
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .help(webPlaying ? bridge.summary :
              [device.name + " · " + device.physicalFormatName, source, player.spatialRenderSummary,
               player.rendererNote, player.dspStatsSummary].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

private struct DetailHeader: View {
    let section: LibrarySection
    let trackCount: Int
    let importFolder: () -> Void
    let rescanLibrary: () -> Void
    @ViewState private var managingSources = false
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(section.rawValue)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(section == .home ? "为内置耳机接口而生的纯净播放器" : "\(trackCount) 首曲目")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            Spacer()
            if section == .folders {
                Button("管理来源") { managingSources = true }
                    .buttonStyle(JacketGlassButtonStyle())
                    .sheet(isPresented: $managingSources) { LibrarySourcesView(add: importFolder) }
            }
            Button(action: rescanLibrary) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("重新扫描已添加路径中的新增或删除文件")
            .disabled(library.isImporting || library.folders.isEmpty)
            Button(action: importFolder) {
                Label("添加音乐", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
            }
            .buttonStyle(JacketGlassButtonStyle(prominent: true, compact: true))
            .handCursor()
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background(.thinMaterial)
    }
}

/// Isolates the "local playback and web playback are mutually exclusive"
/// side effect from ContentView. Observing AudioPlayer/AppleMusicSession at
/// the root re-rendered every mounted library page on every progress tick.
private struct PlaybackMutexObserver: View {
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var appleMusic: AppleMusicSession

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: player.isPlaying) { _, playing in
                if playing {
                    appleMusic.pauseIfPlaying()
                    WebAudioBridge.shared.stop()
                }
            }
    }
}

private struct RuntimeAttachmentObserver: View {
    @EnvironmentObject private var downloader: AppleMusicDownloadTool
    @EnvironmentObject private var runtime: AppleMusicRuntime

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                downloader.attach(runtime: runtime)
                runtime.onReady = { [weak downloader] in
                    downloader?.resumeAfterEnvironmentReady()
                }
            }
    }
}
