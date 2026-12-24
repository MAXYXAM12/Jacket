import AppKit
import JacketCore
import SwiftUI

/// Full-window now playing with a compact transport and readable synced lyrics.
struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var web: AppleMusicSession
    @EnvironmentObject private var library: LibraryStore
    @ViewState private var lines: [LyricLine] = []
    @ViewState private var activeIndex = -1
    @ViewState private var scrubbingTime: Double?
    @ViewState private var manuallyBrowsingLyrics = false
    @ViewState private var showsTrackInfo = false
    let isWeb: Bool
    let onClose: () -> Void
    /// Used only by SnapshotRenderer to exercise long synced-lyrics layouts.
    var previewLines: [LyricLine]?

    private var track: Track? { isWeb ? nil : player.currentTrack }
    private var title: String { isWeb ? (web.track?.title ?? "未播放") : (track?.title ?? "选择一首曲目") }
    private var artist: String { isWeb ? (web.track?.artist ?? "Apple Music") : (track?.artist ?? "Jacket") }
    private var album: String { isWeb ? (web.track?.album ?? "") : (track?.album ?? "") }
    private var artwork: Data? { isWeb ? web.artworkData : track?.artworkData }
    private var position: Double { scrubbingTime ?? (isWeb ? web.position : player.currentTime) }
    private var duration: Double { isWeb ? web.duration : player.duration }
    private var playing: Bool { isWeb ? web.isPlaying : player.isPlaying }
    private var hasTrack: Bool { isWeb ? web.hasTrack : track != nil }
    private var currentFavorite: Bool {
        guard !isWeb, let track else { return false }
        return library.tracks.first(where: { $0.id == track.id })?.isFavorite ?? track.isFavorite
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                topBar
                HStack(spacing: 0) {
                    leftColumn(size: geometry.size)
                        .frame(width: leftWidth(for: geometry.size.width))
                    lyricsColumn(height: geometry.size.height - 64)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(background)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.07, green: 0.065, blue: 0.075))
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showsTrackInfo) {
            if let track {
                TrackDetailView(track: track)
                    .environmentObject(library)
            }
        }
        .onAppear(perform: reloadLyrics)
        .onChange(of: track?.id) { _, _ in reloadLyrics() }
        .onChange(of: position) { _, time in updateActive(time) }
    }

    private func leftWidth(for width: CGFloat) -> CGFloat {
        min(560, max(390, width * 0.46))
    }

    private var background: some View {
        ZStack {
            Color(red: 0.07, green: 0.065, blue: 0.075)
            ArtworkView(data: artwork, title: title, cornerRadius: 0)
                .blur(radius: 100)
                .scaleEffect(1.6)
                .saturation(0.75)
                .opacity(0.40)
            RadialGradient(
                colors: [JacketTheme.accent.opacity(0.10), .clear],
                center: .topTrailing, startRadius: 0, endRadius: 620
            )
            LinearGradient(
                colors: [.black.opacity(0.48), .black.opacity(0.54), .black.opacity(0.70)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .drawingGroup()
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 0) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .handCursor()
                .help("关闭 · Esc")

                Button {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 40, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("切换全屏")
            }
            .foregroundStyle(.white.opacity(0.88))
            .jacketFloatingGlass(cornerRadius: 18)
            .padding(.leading, 94)
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
    }

    private func leftColumn(size: CGSize) -> some View {
        let width = leftWidth(for: size.width)
        let art = min(width - 100, max(210, min(340, (size.height - 300) * 0.64)))
        return VStack(spacing: 17) {
            Spacer(minLength: 8)
            ArtworkView(data: artwork, title: title, cornerRadius: 7)
                .frame(width: art, height: art)
                .shadow(color: .black.opacity(0.50), radius: 32, y: 18)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if !isWeb, let track {
                        HStack(spacing: 8) {
                            Button { library.toggleFavorite(track) } label: {
                                Image(systemName: currentFavorite ? "star.fill" : "star")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(currentFavorite ? JacketTheme.accent : .white.opacity(0.82))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .jacketCircularGlass()
                            .handCursor()
                            .help(currentFavorite ? "取消收藏" : "收藏")

                            Button { showsTrackInfo = true } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .jacketCircularGlass()
                            .handCursor()
                            .help("歌曲信息")
                        }
                        .foregroundStyle(.white.opacity(0.82))
                    }
                }
                Text(album.isEmpty ? artist : "\(artist) — \(album)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.64))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: art, alignment: .leading)

            progressBlock
                .frame(width: art)
            transport
                .frame(width: art)
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 38)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Group {
                if isWeb {
                    Color.clear
                } else {
                    Button {
                        player.playbackMode = player.playbackMode == .shuffle ? .sequential : .shuffle
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 28, height: 32)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(player.playbackMode == .shuffle ? JacketTheme.accent : .white.opacity(0.64))
                    .handCursor()
                    .help(player.playbackMode == .shuffle ? "关闭随机播放" : "随机播放")
                }
            }
            .frame(width: 28, height: 32)

            Spacer()
            HStack(spacing: 24) {
                Button { isWeb ? web.previous() : player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .frame(width: 32, height: 38)
                }
                .buttonStyle(.plain)
                .handCursor()
                .disabled(!hasTrack)

                Button { isWeb ? web.togglePlay() : player.togglePlay() } label: {
                    ZStack {
                        if !isWeb && player.isLoading {
                            Image(systemName:player.pendingAutoplay ? "pause.fill" : "play.fill")
                            ProgressView().controlSize(.regular)
                        } else {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 27, weight: .semibold))
                                .offset(x: playing ? 0 : 2)
                        }
                    }
                    .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .handCursor()
                .disabled(!hasTrack)
                .help(!isWeb && player.isLoading ? (player.pendingAutoplay ? "就绪后保持暂停" : "就绪后自动播放") : (playing ? "暂停" : "播放"))

                Button { isWeb ? web.next() : player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .frame(width: 32, height: 38)
                }
                .buttonStyle(.plain)
                .handCursor()
                .disabled(!hasTrack)
            }
            Spacer()

            Group {
                if isWeb {
                    Color.clear
                } else {
                    Button {
                        switch player.playbackMode {
                        case .loopList: player.playbackMode = .repeatOne
                        case .repeatOne: player.playbackMode = .sequential
                        default: player.playbackMode = .loopList
                        }
                    } label: {
                        Image(systemName: player.playbackMode == .repeatOne ? "repeat.1" : "repeat")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 28, height: 32)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(player.playbackMode == .loopList || player.playbackMode == .repeatOne ? JacketTheme.accent : .white.opacity(0.64))
                    .handCursor()
                    .help("\(player.playbackMode.title)：点击切换循环模式")
                }
            }
            .frame(width: 28, height: 32)
        }
        .foregroundStyle(.white)
    }

    private var progressBlock: some View {
        VStack(spacing: 2) {
            GeometryReader { geometry in
                let ratio = duration > 0 ? min(1, max(0, position / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                    Capsule()
                        .fill(.white.opacity(0.90))
                        .frame(width: geometry.size.width * ratio, height: 4)
                    Circle()
                        .fill(.white)
                        .frame(width: scrubbingTime == nil ? 7 : 11, height: scrubbingTime == nil ? 7 : 11)
                        .offset(x: max(0, geometry.size.width * ratio - (scrubbingTime == nil ? 3.5 : 5.5)))
                        .shadow(radius: 4)
                }
                .frame(height: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0, geometry.size.width > 0 else { return }
                            scrubbingTime = min(1, max(0, value.location.x / geometry.size.width)) * duration
                        }
                        .onEnded { value in
                            guard duration > 0, geometry.size.width > 0 else { return }
                            let target = min(1, max(0, value.location.x / geometry.size.width)) * duration
                            scrubbingTime = nil
                            if isWeb { web.seek(to: target) } else { player.seek(to: target) }
                        }
                )
            }
            .frame(height: 28)
            .disabled(!hasTrack || duration <= 0)

            HStack {
                Text(formatTime(position))
                Spacer()
                Text("-" + formatTime(max(0, duration - position)))
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.58))
        }
    }

    private func lyricsColumn(height: CGFloat) -> some View {
        Group {
            if lines.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(JacketTheme.accent.opacity(0.80))
                    Text(isWeb ? "网页播放暂不支持同步歌词" : "没有找到同步歌词")
                        .font(.system(size: 20, weight: .semibold))
                    if !isWeb {
                        Text("将同名 .lrc 文件放在音频旁，或写入音频的 ©lyr 标签。\n添加后可在这里重新读取，无需重启 Jacket。")
                            .font(.system(size: 12))
                            .foregroundStyle(JacketTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)
                        Button("重新读取歌词", action: reloadLyrics)
                            .buttonStyle(JacketGlassButtonStyle())
                            .handCursor()
                            .disabled(track == nil)
                            .padding(.top, 4)
                    }
                }
                .padding(32)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(30)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            Color.clear.frame(height: max(80, height * 0.25)).id("lyrics-start")
                            ForEach(lines) { line in
                                Button {
                                    if isWeb { web.seek(to: line.time) } else { player.seek(to: line.time) }
                                } label: {
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        // Fixed metrics prevent adjacent lines jumping on active changes.
                                        .font(.system(size: 34, weight: .bold))
                                        .foregroundStyle(line.index == activeIndex ? .white : .white.opacity(0.48))
                                        .blur(radius: line.index == activeIndex ? 0 : 1.8)
                                        .lineSpacing(9)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .handCursor()
                                .id(line.index)
                                .accessibilityHint("跳到这句歌词")
                            }
                            Color.clear.frame(height: max(100, height * 0.30))
                        }
                        .padding(.horizontal, 42)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white, location: 0.09),
                                .init(color: .white, location: 0.88),
                                .init(color: .clear, location: 1)
                            ], startPoint: .top, endPoint: .bottom
                        )
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8).onChanged { _ in manuallyBrowsingLyrics = true }
                    )
                    .overlay(alignment: .bottom) {
                        if manuallyBrowsingLyrics, activeIndex >= 0 {
                            Button("回到当前歌词") {
                                manuallyBrowsingLyrics = false
                                withAnimation(.easeOut(duration: 0.30)) { proxy.scrollTo(activeIndex, anchor: .center) }
                            }
                            .buttonStyle(JacketGlassButtonStyle(compact: true))
                            .handCursor()
                            .padding(.bottom, 22)
                        }
                    }
                    .onChange(of: activeIndex) { _, index in
                        guard !manuallyBrowsingLyrics else { return }
                        withAnimation(.easeOut(duration: 0.30)) {
                            if index >= 0 { proxy.scrollTo(index, anchor: .center) }
                            else { proxy.scrollTo("lyrics-start", anchor: .top) }
                        }
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            if activeIndex >= 0 { proxy.scrollTo(activeIndex, anchor: .center) }
                            else { proxy.scrollTo("lyrics-start", anchor: .top) }
                        }
                    }
                }
            }
        }
    }

    private func reloadLyrics() {
        if let previewLines {
            lines = previewLines
            activeIndex = -1
            updateActive(0)
            return
        }
        guard let track else {
            lines = []
            activeIndex = -1
            return
        }
        lines = LyricsStore.load(for: track)
        manuallyBrowsingLyrics = false
        activeIndex = -1
        updateActive(isWeb ? web.position : player.currentTime)
    }

    private func updateActive(_ time: Double) {
        guard !lines.isEmpty, scrubbingTime == nil else { return }
        // Binary search keeps progress updates cheap even for very long LRC files.
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= time + 0.12 { low = middle + 1 } else { high = middle }
        }
        let found = low - 1
        if found != activeIndex { activeIndex = found }
    }
}
