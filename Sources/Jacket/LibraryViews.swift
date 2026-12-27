import JacketCore
import SwiftUI

struct AlbumGroup: Identifiable {
    let id: String
    let title: String
    let artist: String
    let artworkID: String?
    let tracks: [Track]

    /// Resolved through the bounded artwork cache; never retained as a blob.
    var artworkData: Data? { ArtworkStore.data(for: artworkID) }
}

struct ArtistGroup: Identifiable {
    let id: String
    let name: String
    let artworkID: String?
    let tracks: [Track]

    var artworkData: Data? { ArtworkStore.data(for: artworkID) }
}

struct HomeView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let tracks: [Track]
    let importFolder: () -> Void
    let openAlbum: (AlbumGroup) -> Void
    let openArtist: (ArtistGroup) -> Void
    let navigate: (LibrarySection) -> Void
    let showTrack: (Track) -> Void

    @ViewState private var showListeningStats = false

    private var albums: [AlbumGroup] {
        makeAlbums(from: tracks)
    }

    private func recentAlbums(from albums: [AlbumGroup]) -> [AlbumGroup] {
        var byTrack: [UUID: AlbumGroup] = [:]
        for album in albums {
            for item in album.tracks { byTrack[item.id] = album }
        }
        var seen = Set<String>()
        var result = [AlbumGroup]()
        for event in library.playEvents.sorted(by: { $0.at > $1.at }) {
            if let album = byTrack[event.trackID], seen.insert(album.id).inserted { result.append(album) }
            if result.count == 10 { break }
        }
        return result
    }

    var body: some View {
        if tracks.isEmpty {
            EmptyLibraryView(importFolder: importFolder)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center) {
                        Text("首页")
                            .font(.system(size: 32, weight: .bold))
                        Spacer()
                        Button {
                            let shuffled = tracks.shuffled()
                            if let first = shuffled.first { playback.play(first, queue: shuffled) }
                        } label: {
                            Label("随机播放", systemImage: "shuffle")
                        }
                        .buttonStyle(JacketGlassButtonStyle())
                        .handCursor()
                    }

                    let all = albums
                    let recent = recentAlbums(from: all)
                    if !recent.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最近播放")
                                .font(.system(size: 21, weight: .bold))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24, alignment: .topLeading)], spacing: 26) {
                                ForEach(recent) { album in
                                    AlbumCard(album: album, openArtist: openArtist) { openAlbum(album) }
                                }
                            }
                        }
                    }

                    if !library.playEvents.isEmpty || !library.playCounts.isEmpty {
                        DisclosureGroup("聆听统计", isExpanded: $showListeningStats) {
                            if showListeningStats { listeningSection.padding(.top, 10) }
                        }
                        .font(.system(size: 13, weight: .semibold))
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("资料库")
                            .font(.system(size: 21, weight: .bold))
                        Text("\(all.count) 张专辑 · \(tracks.count) 首歌曲")
                            .font(.system(size: 12))
                            .foregroundStyle(JacketTheme.secondaryText)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 24, alignment: .topLeading)], spacing: 26) {
                            ForEach(all) { album in
                                AlbumCard(album: album, openArtist: openArtist) { openAlbum(album) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.top, 22)
                .padding(.bottom, 160)
            }
        }
    }

    private var hero: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Text("FOR MAC HEADPHONE JACK")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.8)
                    .foregroundStyle(JacketTheme.accent)
                Text("专为 Mac 3.5mm 接口而生的极简播放器")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .lineSpacing(4)
                Button {
                    let shuffled = tracks.shuffled()
                    if let first = shuffled.first {
                        playback.play(first, queue: shuffled)
                    }
                } label: {
                    Label("随机播放全部", systemImage: "shuffle")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 15)
                        .padding(.top, 8)
                .padding(.bottom, 160)
                }
                .buttonStyle(JacketGlassButtonStyle(prominent: true))
                .handCursor()
                .padding(.top, 4)
            }
            Spacer(minLength: 20)
            ZStack {
                if tracks.count > 1 {
                    ArtworkView(data: tracks[1].artworkData, title: tracks[1].album)
                        .frame(width: 142, height: 142)
                        .rotationEffect(.degrees(9))
                        .offset(x: 28, y: 4)
                        .opacity(0.68)
                }
                ArtworkView(data: tracks[0].artworkData, title: tracks[0].album, cornerRadius: 20)
                    .frame(width: 176, height: 176)
                    .rotationEffect(.degrees(-4))
                    .shadow(color: JacketTheme.accent.opacity(0.18), radius: 30, y: 14)
            }
            .padding(.trailing, 26)
        }
        .padding(26)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(
                colors: [JacketTheme.accent.opacity(0.12), JacketTheme.accentWarm.opacity(0.035)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .glassCard(cornerRadius: 24)
    }

    private var stats: some View {
        HStack(spacing: 12) {
            HomeStat(
                value: "\(Set(library.tracks.map(\.albumGroupingKey)).count)",
                label: "专辑",
                icon: "square.stack"
            ) { if let first = albums.first { openAlbum(first) } }
            HomeStat(
                value: "\(Set(library.tracks.flatMap(\.artistNames).map { $0.lowercased() }).count)",
                label: "艺术家",
                icon: "person.2"
            ) {
                if let first = makeArtists(from: library.tracks).first { openArtist(first) }
            }
            HomeStat(value: "\(library.tracks.count)", label: "曲目", icon: "music.note") {
                navigate(.tracks)
            }
            HomeStat(
                value: "\(library.tracks.filter(\.isFavorite).count)",
                label: "收藏",
                icon: "heart"
            ) { navigate(.favorites) }
        }
    }

    private var listening: ListeningStats {
        ListeningStats(
            events: library.playEvents,
            tracks: library.tracks,
            playCounts: library.playCounts
        )
    }

    private var listeningSection: some View {
        let data = listening
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("聆听时长")
                    .font(.system(size: 19, weight: .bold))
                Text(data.totalSeconds > 0
                     ? "最近 4 周 · \(formatDuration(data.totalSeconds))"
                     : "历史累计 \(formatDuration(data.historicalSeconds)) · 最近 4 周暂无记录")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                Spacer()
            }

            recentWeeks(data)
            HStack(alignment: .top, spacing: 16) {
                rankedPanel(title: "最常听的艺术家", items: Array(data.topArtists.prefix(4))) { item in
                    guard let artist = artistGroup(named: item.key, in: library.tracks) else { return }
                    openArtist(artist)
                }
                rankedPanel(title: "最常听的专辑", items: Array(data.topAlbums.prefix(4))) { item in
                    guard let album = albums.first(where: { $0.id == item.key }) else { return }
                    openAlbum(album)
                }
            }
        }
    }

    private func recentWeeks(_ data: ListeningStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Text("").frame(width: 100)
                ForEach(Array(data.recent.prefix(7))) { day in
                    Text(day.day, format: .dateTime.weekday(.abbreviated))
                        .font(.system(size: 9, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<4, id: \.self) { week in
                let days = Array(data.recent.dropFirst(week * 7).prefix(7))
                HStack(spacing: 5) {
                    Text(formatDuration(days.reduce(0) { $0 + $1.seconds }))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .frame(width: 100, alignment: .leading)
                    ForEach(days) { day in
                        let intensity = data.totalSeconds > 0
                            ? min(1, day.seconds / max(1, data.totalSeconds / 12))
                            : 0
                        Circle()
                            .fill(intensity > 0 ? JacketTheme.accent.opacity(0.35 + 0.65 * intensity) : Color.white.opacity(0.08))
                            .frame(width: 6 + 8 * intensity, height: 6 + 8 * intensity)
                            .frame(maxWidth: .infinity, minHeight: 18)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
    }

    private func rankedPanel(
        title: String,
        items: [ListeningStats.Ranked],
        onSelect: @escaping (ListeningStats.Ranked) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            if items.isEmpty {
                Text("还没有收听记录。播放几首曲目后，这里会显示你最常听的内容。")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.tertiaryText)
            } else {
                let peak = items.first?.seconds ?? 1
                ForEach(items) { item in
                    RankedRow(item: item, peak: peak, action: { onSelect(item) })
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18)
    }
}

private func formatDuration(_ seconds: Double) -> String {
    let minutes = Int(seconds / 60)
    if minutes < 60 { return "\(minutes)m" }
    return "\(minutes / 60)h \(minutes % 60)m"
}

private struct RankedRow: View {
    let item: ListeningStats.Ranked
    let peak: Double
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ArtworkView(data: ArtworkStore.data(for: item.artworkID), title: item.title)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(hovering ? JacketTheme.accent : .primary)
                            .lineLimit(1)
                        Spacer()
                        Text(formatDuration(item.seconds))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(JacketTheme.secondaryText)
                    }
                    GeometryReader { geometry in
                        Capsule()
                            .fill(.white.opacity(0.09))
                            .frame(height: 5)
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(JacketTheme.accent.opacity(0.85))
                                    .frame(width: geometry.size.width * min(1, item.seconds / max(1, peak)), height: 5)
                            }
                    }
                    .frame(height: 5)
                    Text(item.subtitle)
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
        .onHover { hovering = $0 }
    }
}

private struct HomeStat: View {
    let value: String
    let label: String
    let icon: String
    var action: (() -> Void)? = nil

    var body: some View {
        Button(action: { action?() }, label: {
            HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(JacketTheme.accent)
                .frame(width: 34, height: 34)
                .background(JacketTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text(label)
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
                Spacer(minLength: 0)
            }
        })
        .buttonStyle(.plain)
        .handCursor()
        .padding(13)
        .contentShape(Rectangle())
    }
}

struct AlbumsView: View {
    let tracks: [Track]
    let importFolder: () -> Void
    let openAlbum: (AlbumGroup) -> Void
    let openArtist: (ArtistGroup) -> Void

    var body: some View {
        if tracks.isEmpty {
            EmptyLibraryView(importFolder: importFolder)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 22, alignment: .topLeading)], spacing: 24) {
                    ForEach(makeAlbums(from: tracks)) { album in
                        AlbumCard(album: album, openArtist: openArtist) { openAlbum(album) }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 160)
            }
        }
    }
}

struct ArtistLink: View {
    @EnvironmentObject private var library: LibraryStore
    let name: String
    let openArtist: (ArtistGroup) -> Void
    @ViewState private var hovering = false

    var body: some View {
        if name.isEmpty || name == "未知艺术家" || name == "多位艺术家" {
            Text(name.isEmpty ? "未知艺术家" : name).foregroundStyle(JacketTheme.secondaryText)
        } else {
            Button {
                if let artist = artistGroup(named: name, in: library.tracks) { openArtist(artist) }
            } label: {
                Text(name)
                    .underline(hovering)
                    .foregroundStyle(hovering ? JacketTheme.accent : JacketTheme.secondaryText)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
            .help("查看艺术家 · " + name)
            .padding(.horizontal, -4).padding(.vertical, -2)
        }
    }
}

// Resolve only on click. Compilation appearances may have a different album artist.
func artistGroup(named name: String, in tracks: [Track]) -> ArtistGroup? {
    let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
    func matches(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(key) == .orderedSame
    }
    let items = tracks.filter { matches($0.displayAlbumArtist) || matches($0.artist) }
    guard !items.isEmpty else { return nil }
    return ArtistGroup(id: key.lowercased(), name: key, artworkID: items.compactMap(\.artworkID).first,
                       tracks: items.sorted(by: artistTrackOrder))
}

private func artistTrackOrder(_ lhs: Track, _ rhs: Track) -> Bool {
    if lhs.album != rhs.album { return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending }
    if (lhs.discNumber ?? 1) != (rhs.discNumber ?? 1) { return (lhs.discNumber ?? 1) < (rhs.discNumber ?? 1) }
    return (lhs.trackNumber ?? Int.max) < (rhs.trackNumber ?? Int.max)
}

private struct AlbumCard: View {
    let album: AlbumGroup
    let openArtist: (ArtistGroup) -> Void
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: AlbumTile.artistSpacing) {
            Button(action: action) {
                AlbumTile(title: album.title, artwork: album.artworkData, hovering: hovering)
            }
            .buttonStyle(.plain)
            .help(album.title)
            .handCursor()
            ArtistLink(name: album.artist, openArtist: openArtist)
                .font(.system(size: 12))
                .lineLimit(1)
        }
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
    }
}

struct AlbumTile: View {
    static let artistSpacing: CGFloat = 3
    let title: String
    let artwork: Data?
    let hovering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(data: artwork, title: title, cornerRadius: 7)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(hovering ? 0.21 : 0.11), radius: hovering ? 10 : 6, y: 3)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
    }
}

struct ArtistsView: View {
    let tracks: [Track]
    let openArtist: (ArtistGroup) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(makeArtists(from: tracks)) { artist in
                    Button { openArtist(artist) } label: {
                        HStack(spacing: 16) {
                            ArtworkView(data: artist.artworkData, title: artist.name)
                                .frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(artist.name)
                                    .font(.system(size: 14, weight: .semibold))
                                Text("\(Set(artist.tracks.map(\.album)).count) 张专辑 · \(artist.tracks.count) 首曲目")
                                    .font(.system(size: 11))
                                    .foregroundStyle(JacketTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(JacketTheme.tertiaryText)
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
                .padding(.bottom, 160)
        }
    }
}

struct FoldersView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let tracks: [Track]
    let showTrack: (Track) -> Void
    /// nil = imported roots; otherwise an absolute directory being browsed.
    @ViewState private var currentPath: String?

    @ViewState private var removal: String?

    private var roots: [String] {
        var imported = library.folders
        // Imported paths often overlap (a home folder plus a folder below it).
        // Show only the outermost root; nested imports remain reachable by
        // drilling down, where they still expose their own remove button.
        let allImported = imported
        imported.removeAll { path in
            allImported.contains { other in other != path && path.hasPrefix(other + "/") }
        }
        var result = imported
        let stray = Set(tracks.map(\.folderPath).filter { path in
            !imported.contains(where: { LibraryStore.contains(path, in: $0) })
        })
        result.append(contentsOf: stray.sorted())
        return result
    }

    private var tracksHere: [Track] {
        guard let currentPath else { return [] }
        return tracks.filter { $0.folderPath == currentPath }
    }

    /// Only one level down: deeper directories are revealed on the next click,
    /// just like a file manager instead of flattening the whole tree.
    private var childDirectories: [(path: String, count: Int)] {
        guard let currentPath else { return [] }
        let prefix = currentPath.hasSuffix("/") ? currentPath : currentPath + "/"
        var counts: [String: Int] = [:]
        for track in tracks where track.folderPath.hasPrefix(prefix) {
            let relative = String(track.folderPath.dropFirst(prefix.count))
            let child = relative.contains("/")
                ? prefix + relative.components(separatedBy: "/").first!
                : track.folderPath
            counts[child, default: 0] += 1
        }
        return counts.map { ($0.key, $0.value) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    private var parentPath: String? {
        guard let currentPath, !roots.contains(currentPath) else { return nil }
        let parent = (currentPath as NSString).deletingLastPathComponent
        return parent == currentPath ? nil : parent
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let currentPath {
                    HStack(spacing: 12) {
                        DetailBackButton(title: "返回上级", action: { self.currentPath = parentPath })
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: currentPath).lastPathComponent)
                                .font(.system(size: 16, weight: .semibold))
                            Text(currentPath)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(JacketTheme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding(.top, 8)
                }

                ForEach(childDirectories, id: \.path) { child in
                    FolderRow(
                        icon: "folder.fill",
                        name: URL(fileURLWithPath: child.path).lastPathComponent,
                        detail: child.path,
                        count: child.count,
                        showsRemove: library.folders.contains(child.path),
                        play: nil,
                        open: { currentPath = child.path },
                        remove: { removal = child.path }
                    )
                }

                ForEach(tracksHere) { track in
                    FolderRow(
                        icon: "music.note",
                        name: track.title,
                        detail: "\(track.artist) · \(track.album)",
                        count: nil,
                        showsRemove: false,
                        play: { playback.play(track, queue: tracksHere) },
                        open: { showTrack(track) },
                        remove: nil
                    )
                }

                if currentPath == nil {
                    ForEach(roots, id: \.self) { path in
                        FolderRow(
                            icon: "folder.fill",
                            name: URL(fileURLWithPath: path).lastPathComponent,
                            detail: library.incompleteFolders.contains(path) ? "未完整读取 · " + path : path,
                            count: tracks.filter { LibraryStore.contains($0.folderPath, in: path) }.count,
                            showsRemove: library.folders.contains(path),
                            play: {
                                let queue = tracks.filter { LibraryStore.contains($0.folderPath, in: path) }
                                if let first = queue.first { playback.play(first, queue: queue) }
                            },
                            open: { currentPath = path },
                            remove: { removal = path }
                        )
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
                .padding(.bottom, 160)
        }
        .alert("从曲库移除文件夹？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { path in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { library.removeFolder(path) }
                .disabled(library.isImporting)
        } message: { path in
            Text("\(path)\n只移除该来源独有的曲目、收藏和播放记录。磁盘上的文件不受影响。")
        }
        .onChange(of: library.folders) { _, _ in
            if let path = currentPath, !FileManager.default.fileExists(atPath: path) {
                currentPath = nil
            }
        }
    }
}

private struct FolderRow: View {
    let icon: String
    let name: String
    let detail: String
    let count: Int?
    let showsRemove: Bool
    let play: (() -> Void)?
    let open: () -> Void
    let remove: (() -> Void)?
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 23))
                .foregroundStyle(icon == "folder.fill" ? JacketTheme.accentWarm : JacketTheme.accent)
                .frame(width: 42)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(hovering ? JacketTheme.accent : .primary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            .onHover { hovering = $0 }
            Spacer()
            if let count {
                Text("\(count) 首")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            if let play {
                Button(action: play) {
                    Image(systemName: "play.circle")
                        .font(.system(size: 21))
                }
                .buttonStyle(.plain)
                .handCursor()
            }
            if showsRemove, let remove {
                Button(action: remove) {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 18))
                        .foregroundStyle(JacketTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("仅从 Jacket 曲库移除，不删除原始文件")
            }
        }
        .padding(16)
        .contentShape(Rectangle())
    }
}

struct TrackCollectionView: View {
    @EnvironmentObject private var library: LibraryStore
    let title: String
    let subtitle: String
    let tracks: [Track]
    let importFolder: () -> Void
    let showTrack: (Track) -> Void

    var body: some View {
        if tracks.isEmpty && !library.tracks.isEmpty {
            ContentUnavailableView("暂无收藏", systemImage: "heart", description: Text("点击曲目旁的爱心即可收藏。"))
        } else if tracks.isEmpty {
            EmptyLibraryView(importFolder: importFolder)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TrackListView(tracks: tracks, showsHeader: true, showTrack: showTrack)
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 160)
            }
        }
    }
}

struct TrackListView: View {
    let tracks: [Track]
    let showsHeader: Bool
    let showTrack: (Track) -> Void

    var body: some View {
        LazyVStack(spacing: 3) {
            if showsHeader {
                HStack(spacing: 12) {
                    Text("#").frame(width: 24)
                    Text("标题").frame(maxWidth: .infinity, alignment: .leading)
                    Text("专辑").frame(width: 170, alignment: .leading)
                    Text("时长").frame(width: 48, alignment: .trailing)
                    Text("").frame(width: 54)
                }
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(JacketTheme.tertiaryText)
                .padding(.horizontal, 12)
                .padding(.bottom, 5)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, index: index + 1, queue: tracks, showTrack: showTrack)
            }
        }
    }
}

private struct TrackRow: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let track: Track
    let index: Int
    let queue: [Track]
    let showTrack: (Track) -> Void
    @ViewState private var hovering = false
    @ViewState private var selected = false

    private var isCurrent: Bool {
        playback.currentTrackID == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isCurrent && playback.isPlaying {
                    Image(systemName: "waveform")
                        .foregroundStyle(JacketTheme.accent)
                } else {
                    Text("\(index)")
                        .foregroundStyle(isCurrent ? JacketTheme.accent : JacketTheme.tertiaryText)
                }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .frame(width: 24)

            ArtworkView(data: track.artworkData, title: track.album, cornerRadius: 7)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? JacketTheme.accent : .primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(track.album)
                .font(.system(size: 11))
                .foregroundStyle(JacketTheme.secondaryText)
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)

            Text(formatTime(track.duration))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 48, alignment: .trailing)

            Button { library.toggleFavorite(track) } label: {
                Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(track.isFavorite ? JacketTheme.accentWarm : JacketTheme.tertiaryText)
            }
            .buttonStyle(.plain)
            .handCursor()
            .frame(width: 24)
            .opacity(track.isFavorite || hovering || selected ? 1 : 0)
            .accessibilityHidden(!(track.isFavorite || hovering || selected))

            Button { showTrack(track) } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(JacketTheme.tertiaryText)
            }
            .buttonStyle(.plain)
            .handCursor()
            .frame(width: 24)
            .opacity(hovering || selected ? 1 : 0)
            .accessibilityHidden(!(hovering || selected))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? JacketTheme.accent.opacity(0.12) : (isCurrent ? JacketTheme.accent.opacity(0.07) : (hovering ? .primary.opacity(0.035) : .clear)))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { playback.play(track, queue: queue) }
        .onTapGesture(count: 1) { selected.toggle() }
        .handCursor()
        .onHover { hovering = $0 }
        .contextMenu {
            Button {
                playback.spatialExport.choose(track:track,player:playback.player)
            } label: {
                Label("导出空间音频 WAV…",systemImage:"waveform.badge.plus")
            }
        }
    }
}

struct CollectionDetailView: View {
    @EnvironmentObject private var playback: PlaybackFacade
    @Environment(\.dismiss) private var dismiss
    let title: String
    let subtitle: String
    let artworkData: Data?
    let tracks: [Track]
    let showTrack: (Track) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                ArtworkView(data: artworkData, title: title, cornerRadius: 20)
                    .frame(width: 144, height: 144)
                    .shadow(radius: 24, y: 10)
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Text("\(tracks.count) 首曲目 · \(formatTime(tracks.reduce(0) { $0 + $1.duration }))")
                        .font(.system(size: 11))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    Button {
                        if let first = tracks.first {
                            playback.play(first, queue: tracks)
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .padding(.horizontal, 14)
                    }
                    .buttonStyle(JacketGlassButtonStyle(prominent: true))
                    .handCursor()
                    .padding(.top, 4)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .accessibilityLabel("关闭")
                    Spacer()
                }
                .frame(height: 144)
            }
            .padding(28)
            .background(.regularMaterial)

            ScrollView {
                TrackListView(tracks: tracks, showsHeader: true, showTrack: showTrack)
                    .padding(20)
            }
            .background(JacketTheme.background)
        }
        .frame(minWidth: 880, minHeight: 650)
        .tint(JacketTheme.accent)
    }
}

struct EmptyLibraryView: View {
    let importFolder: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(JacketTheme.accent.opacity(0.10))
                    .frame(width: 96, height: 96)
                Image(systemName: "headphones")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(JacketTheme.accent)
            }
            VStack(spacing: 7) {
                Text("从这里开始聆听")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Text("从访达拖入文件或文件夹，也可以点击下方按钮多选。\n不会移动、重命名或修改你的原始文件。")
                    .font(.system(size: 12))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }
            Button(action: importFolder) {
                Label("添加音乐…", systemImage: "plus.circle").fixedSize()
            }
            .buttonStyle(JacketGlassButtonStyle(prominent: true))
            .handCursor()
            Text("支持 MP3、M4A、AAC、WAV、AIFF、FLAC、ALAC")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

func makeArtists(from tracks: [Track]) -> [ArtistGroup] {
    var groups: [String: (name: String, tracks: [Track])] = [:]
    for track in tracks {
        for name in track.artistNames {
            let key = name.lowercased()
            if groups[key] == nil { groups[key] = (name, []) }
            groups[key]?.tracks.append(track)
        }
    }
    return groups.map { key, group in
        ArtistGroup(id: key, name: group.name, artworkID: group.tracks.compactMap(\.artworkID).first,
                    tracks: group.tracks.sorted(by: artistTrackOrder))
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

func makeAlbums(from tracks: [Track]) -> [AlbumGroup] {
    // Release-folder-aware grouping preserves compilations and separates unrelated releases.
    Dictionary(grouping: tracks, by: \.albumGroupingKey)
        .map { key, tracks in
            let albumArtists = Set(tracks.compactMap { track in
                let value = track.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            })
            let trackArtists = Set(tracks.map { $0.artist })
            let displayArtist = albumArtists.count == 1 ? albumArtists.first!
                : (trackArtists.count > 1 || albumArtists.count > 1 ? "多位艺术家" : tracks.first?.displayAlbumArtist ?? "未知艺术家")

            return AlbumGroup(
                id: key,
                title: tracks.first?.album ?? "未知专辑",
                artist: displayArtist,
                artworkID: tracks.first(where: { $0.artworkID != nil })?.artworkID,
                tracks: tracks.sorted { lhs, rhs in
                    let leftDisc = lhs.discNumber ?? 1
                    let rightDisc = rhs.discNumber ?? 1
                    if leftDisc != rightDisc { return leftDisc < rightDisc }
                    let left = lhs.trackNumber ?? Int.max
                    let right = rhs.trackNumber ?? Int.max
                    if left != right { return left < right }
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
}
