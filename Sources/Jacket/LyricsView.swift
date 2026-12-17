import JacketCore
import SwiftUI

/// Full-window now-playing screen modelled after Apple Music's desktop
/// lyrics view: artwork + transport on the left, large scrolling lyrics on
/// the right, over a blurred version of the cover. It replaces the whole
/// interface (no sheet, no popover) and returns with the back button.
struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var web: AppleMusicSession
    @EnvironmentObject private var library: LibraryStore
    @ViewState private var lines: [LyricLine] = []
    @ViewState private var activeIndex = -1
    let isWeb: Bool
    let onClose: () -> Void

    private var track: Track? { isWeb ? nil : player.currentTrack }
    private var title: String { isWeb ? (web.track?.title ?? "未播放") : (track?.title ?? "选择一首曲目") }
    private var artist: String {
        isWeb ? (web.track?.artist ?? "Apple Music") : (track?.artist ?? "Jacket")
    }
    private var album: String { isWeb ? (web.track?.album ?? "") : (track?.album ?? "") }
    private var artwork: Data? { isWeb ? web.artworkData : track?.artworkData }
    private var position: Double { isWeb ? web.position : player.currentTime }
    private var duration: Double { isWeb ? web.duration : player.duration }
    private var playing: Bool { isWeb ? web.isPlaying : player.isPlaying }
    private var currentFavorite: Bool {
        guard !isWeb, let track else { return false }
        return library.tracks.first(where: { $0.id == track.id })?.isFavorite ?? track.isFavorite
    }

    var body: some View {
        GeometryReader { geometry in
            let leftWidth = max(360, min(520, geometry.size.width * 0.42))
            VStack(spacing: 0) {
                topBar
                HStack(alignment: .top, spacing: 0) {
                    leftColumn(size: geometry.size, width: leftWidth)
                    lyricsColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background(background)
        }
        .background(JacketTheme.background)
        .preferredColorScheme(.dark)
        .onAppear(perform: reloadLyrics)
        .onChange(of: track?.id) { _, _ in reloadLyrics() }
        .onChange(of: position) { _, time in updateActive(time) }
    }

    private var background: some View {
        ZStack {
            ArtworkView(data: artwork, title: title, cornerRadius: 0)
                .blur(radius: 90)
                .scaleEffect(1.7)
                .opacity(0.42)
                .ignoresSafeArea()
            LinearGradient(
                colors: [Color.black.opacity(0.30), Color.black.opacity(0.58)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    private var topBar: some View {
        HStack {
            DetailBackButton(title: "返回", action: onClose)
            Spacer()
            Text("正在播放")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            Color.clear.frame(width: 180)
        }
        .padding(.horizontal, 22)
        // Traffic lights sit around y=14; lift the 36 pt control so its
        // centre lands on that line. A fixed height is essential: without it
        // the VStack stretched this HStack and centred its contents, which is
        // the large empty band users saw above the artwork.
        .padding(.top, -8)
        .frame(height: 36, alignment: .top)
    }

    private func leftColumn(size: CGSize, width: CGFloat) -> some View {
        let art = min(width - 100, max(200, size.height * 0.30))
        return VStack(spacing: 18) {
            // Keep the artwork near the top of the column. A flexible Spacer
            // here vertically centred the whole stack and left a large blank
            // band between the back button and the cover.
            ArtworkView(data: artwork, title: title, cornerRadius: 18)
                .frame(width: art, height: art)
                .shadow(color: .black.opacity(0.55), radius: 34, y: 18)

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .foregroundStyle(.white)
                HStack(spacing: 6) {
                    Text(artist)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    if !album.isEmpty {
                        Text("— \(album)")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)

            progressBlock
                .padding(.horizontal, 2)

            HStack(spacing: 28) {
                if !isWeb {
                    Button {
                        let modes = PlaybackMode.allCases
                        if let index = modes.firstIndex(of: player.playbackMode) {
                            player.playbackMode = modes[(index + 1) % modes.count]
                        }
                    } label: {
                        Image(systemName: player.playbackMode.systemImage)
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 30)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("\(player.playbackMode.title)：\(player.playbackMode.detail)")
                }

                Spacer()

                Button(action: { isWeb ? web.previous() : player.previous() }, label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white)
                })
                .buttonStyle(.plain)
                .handCursor()
                .disabled(isWeb ? !web.hasTrack : player.currentTrack == nil)

                Button(action: { isWeb ? web.togglePlay() : player.togglePlay() }, label: {
                    ZStack {
                        Circle().fill(.white).frame(width: 46, height: 46)
                        if !isWeb && player.isLoading {
                            ProgressView().controlSize(.small).tint(.black)
                        } else {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: playing ? 0 : 1)
                        }
                    }
                })
                .buttonStyle(.plain)
                .handCursor()
                .disabled(!playing && (isWeb ? !web.hasTrack : player.currentTrack == nil))

                Button(action: { isWeb ? web.next() : player.next() }, label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white)
                })
                .buttonStyle(.plain)
                .handCursor()
                .disabled(isWeb ? !web.hasTrack : player.currentTrack == nil)

                Spacer()

                if isWeb {
                    Color.clear.frame(width: 30)
                } else {
                    Button(action: {
                        if let track { library.toggleFavorite(track) }
                    }, label: {
                        Image(systemName: currentFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 14))
                            .foregroundStyle(currentFavorite ? JacketTheme.accentWarm : .white.opacity(0.68))
                            .frame(width: 30)
                    })
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 44)
        .frame(width: width, alignment: .top)
    }

    private var progressBlock: some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                let ratio = duration > 0 ? min(1, max(0, position / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.18))
                        .frame(height: 4)
                    Capsule()
                        .fill(.white.opacity(0.86))
                        .frame(width: geometry.size.width * ratio, height: 4)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            guard duration > 0, geometry.size.width > 0 else { return }
                            let target = min(1, max(0, value.location.x / geometry.size.width)) * duration
                            if isWeb { web.seek(to: target) } else { player.seek(to: target) }
                        }
                )
            }
            .frame(height: 26)
            .padding(.vertical, -8)

            HStack {
                Text(formatTime(position))
                Spacer()
                Text("-" + formatTime(max(0, duration - position)))
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.55))
        }
    }

    private var lyricsColumn: some View {
        Group {
            if lines.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.white.opacity(0.30))
                    Text(isWeb ? "网页播放暂无同步歌词" : "这首歌没有找到同步歌词")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.78))
                    if !isWeb {
                        Text("在同目录放置同名 .lrc 文件，或在音频文件中写入 ©lyr 标签，重新打开歌词即可显示。")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.42))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 40)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(lines) { line in
                                Button(action: {
                                    if isWeb { web.seek(to: line.time) } else { player.seek(to: line.time) }
                                }, label: {
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(.system(
                                            size: line.index == activeIndex ? 31 : 27,
                                            weight: line.index == activeIndex ? .bold : .semibold,
                                            design: .rounded
                                        ))
                                        .foregroundStyle(line.index == activeIndex ? .white : .white.opacity(0.32))
                                        .lineSpacing(6)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                })
                                .buttonStyle(.plain)
                                .handCursor()
                                .id(line.index)
                            }
                        }
                        .padding(.horizontal, 48)
                        .padding(.vertical, 160)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white.opacity(0.35), location: 0.12),
                                .init(color: .white, location: 0.28),
                                .init(color: .white, location: 0.78),
                                .init(color: .white.opacity(0.35), location: 0.92),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onChange(of: activeIndex) { _, index in
                        guard index >= 0 else { return }
                        withAnimation(.easeOut(duration: 0.32)) {
                            proxy.scrollTo(index, anchor: .center)
                        }
                    }
                    .onAppear {
                        if activeIndex >= 0 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                proxy.scrollTo(activeIndex, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private func reloadLyrics() {
        guard let track else {
            lines = []
            activeIndex = -1
            return
        }
        lines = LyricsStore.load(for: track)
        activeIndex = -1
        updateActive(position)
    }

    private func updateActive(_ time: Double) {
        guard !lines.isEmpty else { return }
        var found = -1
        for (index, line) in lines.enumerated() where line.time <= time + 0.12 {
            found = index
        }
        if found != activeIndex { activeIndex = found }
    }
}
