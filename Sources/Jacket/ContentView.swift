import AppKit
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

struct ContentView: View {
    // Deliberately only the library store is observed here. AudioPlayer
    // publishes currentTime many times a second, and AppleMusicSession
    // publishes web playback progress; observing either at this level made
    // every scroll view and button in the window re-evaluate continuously.
    @EnvironmentObject private var library: LibraryStore
    @ViewState private var appleMusicMounted = false
    @ViewState private var selection: LibrarySection = ContentView.initialSection
    @ViewState private var searchText = ""
    @ViewState private var selectedTrack: Track?
    @ViewState private var openAlbum: AlbumGroup?
    @ViewState private var openArtist: ArtistGroup?
    @ViewState private var albumBackTitle = "返回专辑"
    @ViewState private var albumVisible = false
    @ViewState private var artistVisible = false
    @ViewState private var albumReturnsToArtist = false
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
                || $0.folderPath.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                selection: $selection,
                searchText: $searchText,
                importFolder: importFolder,
                importFiles: importFiles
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
                    // Visited sections and detail pages stay mounted. Only
                    // opacity / hit-testing change, so coming back never
                    // re-creates a ScrollView at the top.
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

                    if let album = openAlbum {
                        AlbumPageView(
                            album: album,
                            backTitle: albumBackTitle,
                            onBack: backFromAlbum,
                            showTrack: { selectedTrack = $0 }
                        )
                        .opacity(albumVisible ? 1 : 0)
                        .allowsHitTesting(albumVisible)
                        .accessibilityHidden(!albumVisible)
                    }
                    if let artist = openArtist {
                        ArtistPageView(
                            artist: artist,
                            onBack: { artistVisible = false },
                            openAlbum: { album in
                                openAlbum = album
                                albumBackTitle = "返回艺术家"
                                albumReturnsToArtist = true
                                artistVisible = false
                                albumVisible = true
                            },
                            showTrack: { selectedTrack = $0 }
                        )
                        .opacity(artistVisible ? 1 : 0)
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
        .navigationSplitViewStyle(.balanced)
        .navigationTitle("")
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: columnVisibility)
        .onAppear {
            configureWindowChrome()
            library.startAutoRescan()
        }
        .onChange(of: selection) { _, _ in
            // Hide, do not destroy: returning later keeps scroll positions.
            albumVisible = false
            artistVisible = false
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
                openAlbum: openAlbumFromLibrary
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
        openAlbum = album
        albumBackTitle = "返回专辑"
        albumReturnsToArtist = false
        artistVisible = false
        albumVisible = true
    }

    private func openArtistFromLibrary(_ artist: ArtistGroup) {
        albumBackTitle = "返回专辑"
        albumReturnsToArtist = false
        openArtist = artist
        albumVisible = false
        artistVisible = true
    }

    private func backFromAlbum() {
        albumVisible = false
        if albumReturnsToArtist {
            albumReturnsToArtist = false
            artistVisible = true
        }
    }

    private func importFolder() {
        guard let url = FilePicker.chooseFolder() else { return }
        Task { await library.importFolder(url) }
    }

    private func importFiles() {
        let urls = FilePicker.chooseFiles()
        guard !urls.isEmpty else { return }
        Task { await library.importFiles(urls) }
    }
}

private struct SidebarView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openSettings) private var openSettings
    @AppStorage(jacketSettingsPageKey) private var settingsPage = "basic"
    @Binding var selection: LibrarySection
    @Binding var searchText: String
    let importFolder: () -> Void
    let importFiles: () -> Void
    @ViewState private var hoveredSection: LibrarySection?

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

            Spacer()

            VStack(alignment: .leading, spacing: 3) {
                Text("设置")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(JacketTheme.tertiaryText)
                    .padding(.leading, 22)
                    .padding(.bottom, 8)
                settingsEntry(title: "播放与 DSP", page: "basic", icon: "slider.horizontal.3")
                settingsEntry(title: "空间音频", page: "advanced", icon: "headphones")
            }
            .padding(.bottom, 14)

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
                row(for: section)
            }
        }
    }

    @ViewBuilder
    func settingsEntry(title: String, page: String, icon: String) -> some View {
        let active = settingsPage == page
        Button {
            settingsPage = page
            openSettings()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                Spacer()
                if active {
                    Circle()
                        .fill(JacketTheme.accent)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(active ? Color.primary : JacketTheme.secondaryText)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Color.primary.opacity(0.075) : Color.clear)
            }
        }
        .buttonStyle(.plain)
        .handCursor()
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 9)
    }

    @ViewBuilder
    func row(for section: LibrarySection) -> some View {
        let hovering = hoveredSection == section
        Button {
            selection = section
        } label: {
            HStack(spacing: 12) {
                Image(systemName: section.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                    .frame(width: 20)
                Text(section.rawValue)
                    .font(.system(size: 13, weight: selection == section ? .semibold : .regular))
                Spacer()
            }
            .foregroundStyle(
                selection == section
                    ? Color.primary
                    : (hovering ? Color.primary.opacity(0.90) : JacketTheme.secondaryText)
            )
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        selection == section
                            ? Color.primary.opacity(0.075)
                            : (hovering ? Color.primary.opacity(0.04) : Color.clear)
                    )
            }
            .overlay {
                if hovering && selection != section {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.10), lineWidth: 0.7)
                }
            }
            .scaleEffect(hovering ? 1.012 : 1)
            .animation(.easeOut(duration: 0.15), value: hoveredSection)
        }
        .buttonStyle(.plain)
        .handCursor()
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hoveredSection = inside ? section : nil
        }
        .padding(.horizontal, 9)
    }
}

private struct AppIconBadge: View {
    /// Uses the real bundled app icon (same artwork as the Dock / Finder),
    /// cropped out of the transparent macOS icon margin so it fills the badge.
    private var icon: NSImage {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let source = NSImage(contentsOf: url),
           let bitmap = source.representations
               .compactMap({ $0 as? NSBitmapImageRep })
               .max(by: { $0.pixelsWide < $1.pixelsWide }),
           let cgImage = bitmap.cgImage {
            let side = min(cgImage.width, cgImage.height)
            let inset = Int((Double(side) * 100.0 / 1024.0).rounded())
            let crop = CGRect(
                x: (cgImage.width - side) / 2 + inset,
                y: (cgImage.height - side) / 2 + inset,
                width: side - inset * 2,
                height: side - inset * 2
            )
            if crop.width > 0, let cropped = cgImage.cropping(to: crop) {
                return NSImage(cgImage: cropped, size: NSSize(width: crop.width, height: crop.height))
            }
            return source
        }
        return NSApp.applicationIconImage ?? NSImage()
    }

    var body: some View {
        Image(nsImage: icon)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(player.outputDevice.isHogOwnedByThisProcess ? .green : .orange)
                    .frame(width: 7, height: 7)
                Text(player.outputDevice.isHogOwnedByThisProcess ? "Hog 独占输出" : "未锁定输出")
                    .font(.system(size: 10, weight: .medium))
                Spacer()
                Text(String(format: "%.1f kHz", player.playbackSampleRate / 1000))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(JacketTheme.accent)
            }
            Text(player.outputDevice.name)
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
                .lineLimit(1)
            Text(player.dspStatsSummary)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct DetailHeader: View {
    let section: LibrarySection
    let trackCount: Int
    let importFolder: () -> Void
    let rescanLibrary: () -> Void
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
            Button(action: rescanLibrary) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("重新扫描已添加路径中的新增或删除文件")
            .disabled(library.isImporting)
            Button(action: importFolder) {
                Label("添加音乐", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .buttonStyle(JacketGlassButtonStyle(prominent: true))
            .handCursor()
            .controlSize(.large)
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
