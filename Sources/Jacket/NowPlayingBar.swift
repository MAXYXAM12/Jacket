import JacketCore
import SwiftUI

struct NowPlayingBar: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var web: AppleMusicSession
    @ViewState private var showsPlaylist = false
    @ViewState private var showsInfo = false

    /// Which section is on screen. On the Apple Music pane this bar stands in
    /// for the web player's own transport, which is hidden by injected CSS.
    var section: LibrarySection = .home
    /// Full-window now-playing / lyrics screen lives in ContentView instead
    /// of a sheet so it replaces the whole interface like Apple Music.
    var onOpenLyrics: ((Bool) -> Void)?

    /// On the streaming pane the bar is the web player's transport. Elsewhere
    /// it stays on the web track only while that is what you can hear, so
    /// walking away from the pane does not hide a playing stream.
    private var isWeb: Bool {
        guard web.hasTrack else { return false }
        if section == .appleMusic { return true }
        guard web.isPlaying else { return false }
        return !(player.isPlaying && player.currentTrack != nil)
    }

    private var currentFavorite: Bool {
        guard let current = player.currentTrack else { return false }
        return library.tracks.first(where: { $0.id == current.id })?.isFavorite ?? current.isFavorite
    }

    private var title: String {
        if isWeb { return web.track?.title ?? "" }
        return player.currentTrack?.title ?? "选择一首曲目开始"
    }

    private var subtitle: String {
        if isWeb {
            let parts = [web.track?.artist ?? "", web.track?.album ?? ""].filter { !$0.isEmpty }
            return parts.isEmpty ? "Apple Music" : parts.joined(separator: " · ")
        }
        return player.currentTrack?.artist ?? "Jacket · Headphone Audio"
    }

    private var artwork: Data? {
        isWeb ? web.artworkData : player.currentTrack?.artworkData
    }

    private var isPlaying: Bool {
        isWeb ? web.isPlaying : player.isPlaying
    }

    private var canTransport: Bool {
        isWeb ? web.hasTrack : player.currentTrack != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if isWeb {
                WebProgressView(position: web.position, duration: web.duration, onSeek: { web.seek(to: $0) })
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            } else {
                WaveformProgressView()
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }

            HStack(spacing: 16) {
                HStack(spacing: 12) {
                    ArtworkView(
                        data: artwork,
                        title: (isWeb ? web.track?.album : player.currentTrack?.album) ?? "Jacket",
                        cornerRadius: 10
                    )
                    .frame(width: 54, height: 54)
                    .shadow(radius: 8, y: 4)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpenLyrics?(isWeb) }
                    .handCursor()
                    .help("打开歌词界面")

                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(JacketTheme.secondaryText)
                                .lineLimit(1)
                            if isWeb {
                                Text(web.track?.isPreview == true ? "试听" : "APPLE MUSIC")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .tracking(0.5)
                                    .foregroundStyle(JacketTheme.accent)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(JacketTheme.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .frame(maxWidth: 240, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpenLyrics?(isWeb) }
                    .handCursor()

                    if isWeb {
                        Button {
                            web.downloadCurrentPage()
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .foregroundStyle(JacketTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .disabled(!web.canDownloadCurrentPage)
                        .help("用 apple-music-downloader 下载这一页")
                    } else if let current = player.currentTrack {
                        Button { library.toggleFavorite(current) } label: {
                            Image(systemName: currentFavorite ? "heart.fill" : "heart")
                                .foregroundStyle(currentFavorite ? JacketTheme.accentWarm : JacketTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 18) {
                    if !isWeb {
                        Button {
                            let modes = PlaybackMode.allCases
                            if let index = modes.firstIndex(of: player.playbackMode) {
                                player.playbackMode = modes[(index + 1) % modes.count]
                            }
                        } label: {
                            Image(systemName: player.playbackMode.systemImage)
                                .font(.system(size: 14))
                                .foregroundStyle(player.playbackMode == .sequential ? JacketTheme.secondaryText : JacketTheme.accent)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .help("\(player.playbackMode.title)：\(player.playbackMode.detail)")
                    }

                    Button {
                        isWeb ? web.previous() : player.previous()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .disabled(!canTransport)

                    Button {
                        isWeb ? web.togglePlay() : player.togglePlay()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(.white)
                                .frame(width: 38, height: 38)
                            let pause = !isWeb && player.isLoading ? player.pendingAutoplay : isPlaying
                            Image(systemName: pause ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: pause ? 0 : 1)
                                .accessibilityLabel(pause ? "暂停" : "播放")
                        }
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .disabled(!canTransport)
                    .help(!isWeb && player.isLoading ? (player.pendingAutoplay ? "就绪后保持暂停" : "就绪后自动播放") : (isPlaying ? "暂停" : "播放"))
                    .shadow(color: .primary.opacity(0.12), radius: 8)

                    Button {
                        isWeb ? web.next() : player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .disabled(!canTransport)

                    if isWeb {
                        Button {
                            web.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13))
                                .foregroundStyle(JacketTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .help("重新载入 Apple Music 页面")
                    } else {
                        Button { showsPlaylist.toggle() } label: {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.system(size: 14))
                                .foregroundStyle(showsPlaylist ? JacketTheme.accent : JacketTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .help("播放列表")

                        Button { showsInfo = true } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(JacketTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .help("音频分析（任何时候都可查看）")
                    }
                }
                .popover(isPresented: $showsPlaylist, arrowEdge: .bottom) {
                    PlaylistPopoverView()
                }
                .sheet(isPresented: $showsInfo) {
                    if let track = player.currentTrack {
                        TrackDetailView(track: track)
                            .environmentObject(library)
                    } else {
                        AudioAnalysisEmptyView(analysis: player.analysis)
                    }
                }

                HStack(spacing: 15) {
                    if isWeb {
                        MetricBlock(label: "SOURCE", value: "WEB", tint: JacketTheme.accent)
                        MetricBlock(
                            label: "MODE",
                            value: web.track?.isPreview == true ? "试听" : "在线",
                            tint: web.track?.isPreview == true ? JacketTheme.accentWarm : .white
                        )
                    } else if let analysis = player.analysis {
                        MetricBlock(label: "LUFS", value: formatDecibels(analysis.loudnessLufs))
                        MetricBlock(
                            label: "dBTP≈",
                            value: formatDecibels(analysis.truePeakDb),
                            tint: analysis.truePeakDb > 0 ? JacketTheme.accentWarm : .primary
                        )
                    } else {
                        MetricBlock(label: "ENGINE", value: player.engineRateSummary, tint: JacketTheme.accent)
                    }

                    PlaybackVolumeControl()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 11)
        }
        .jacketFloatingGlass(cornerRadius: 18)
        .alert("播放提示", isPresented: errorPresented) {
            Button("好") { player.errorMessage = nil }
        } message: {
            Text(player.errorMessage ?? "")
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { player.errorMessage != nil },
            set: { if !$0 { player.errorMessage = nil } }
        )
    }
}

/// Keep native slider tracking local. Device writes use latest-value sampling
/// rather than one Core Audio transaction per mouse event.
private struct PlaybackVolumeControl: View {
    @EnvironmentObject private var player: AudioPlayer
    @ViewState private var draft: Double?
    @ViewState private var editingDeviceUID: String?
    @ViewState private var dragInvalidated = false
    @ViewState private var pending: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: player.volumeSymbol)
                .font(.system(size: 11))
                .foregroundStyle(player.volumeState.isSilent ? JacketTheme.accentWarm : JacketTheme.secondaryText)
                .frame(width: 15)
            Slider(value: Binding(
                get: { draft ?? Double(player.volume) },
                set: update
            ), in: 0...1, onEditingChanged: editingChanged)
            .frame(width: 72)
            .controlSize(.small)
            .accessibilityLabel("输出音量")
            .help("输出音量 · \(player.volumeRangeSummary)")
            Text(player.volumeReadout)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 56, alignment: .trailing)
                .help(player.usesHardwareVolume
                      ? "设备音量 \(player.volumeReadout) · \(player.volumeRangeSummary) · 与系统音量同步"
                      : "数字音量 \(player.volumeReadout) · 设备未提供软件音量控制")
        }
        .onChange(of: player.selectedOutputDevice?.uid) { _, _ in
            // Do not carry a gesture from one output route onto another.
            if draft != nil {
                dragInvalidated = true
                cancel()
            }
        }
        .onDisappear { finish() }
    }

    private func editingChanged(_ editing: Bool) {
        if editing {
            dragInvalidated = false
            editingDeviceUID = player.selectedOutputDevice?.uid
            draft = Double(player.volume)
        } else {
            finish()
        }
    }

    private func update(_ value: Double) {
        guard !dragInvalidated else { return }
        // Keyboard and accessibility can change the slider without a drag.
        guard draft != nil else {
            if Float(value) != player.volume { player.commitControlVolume(Float(value)) }
            return
        }
        draft = value
        guard pending == nil else { return }
        pending = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 33_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            pending = nil
            guard let draft, editingDeviceUID == player.selectedOutputDevice?.uid else { return }
            player.previewControlVolume(Float(draft))
        }
    }

    private func finish() {
        let final = draft
        let sameDevice = !dragInvalidated && editingDeviceUID == player.selectedOutputDevice?.uid
        dragInvalidated = false
        cancel()
        if let final, sameDevice { player.commitControlVolume(Float(final)) }
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        draft = nil
        editingDeviceUID = nil
    }
}

/// Plain progress line for web playback: there is no decoded waveform to draw
/// for a stream, so the bar shows position, elapsed and remaining time.
private struct WebProgressView: View {
    let position: Double
    let duration: Double
    var onSeek: (Double) -> Void

    @ViewState private var scrubbing: Double?

    private var current: Double { scrubbing ?? position }

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, current / duration))
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.primary.opacity(0.10))
                        .frame(height: 4)
                    Capsule()
                        .fill(JacketTheme.accent.opacity(0.82))
                        .frame(width: max(0, geometry.size.width * progress), height: 4)
                    Circle()
                        .fill(.primary.opacity(0.95))
                        .frame(width: 7, height: 7)
                        .offset(x: max(0, geometry.size.width * progress - 3.5))
                }
                .frame(width: geometry.size.width, height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard duration > 0, geometry.size.width > 0 else { return }
                            let ratio = min(1, max(0, gesture.location.x / geometry.size.width))
                            scrubbing = ratio * duration
                        }
                        .onEnded { gesture in
                            guard duration > 0, geometry.size.width > 0 else { return }
                            let ratio = min(1, max(0, gesture.location.x / geometry.size.width))
                            scrubbing = nil
                            onSeek(ratio * duration)
                        }
                )
            }
            .frame(height: 30)

            HStack {
                Text(formatTime(current))
                Spacer()
                Text(duration > 0 ? "Apple Music · 网页播放" : "等待网页播放")
                    .foregroundStyle(JacketTheme.accent)
                Spacer()
                Text("-" + formatTime(max(0, duration - current)))
            }
            .font(.system(size: 8, weight: .medium, design: .monospaced))
            .foregroundStyle(JacketTheme.tertiaryText)
        }
    }
}

private struct WaveformProgressView: View {
    @EnvironmentObject private var player: AudioPlayer
    @ViewState private var scrubbingTime: Double?

    private var currentTime: Double {
        scrubbingTime ?? player.currentTime
    }

    private var progress: Double {
        guard player.duration > 0 else { return 0 }
        return min(1, max(0, currentTime / player.duration))
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let samples = waveform
                let pitch: CGFloat = 3.1
                let count = max(1, min(samples.count, Int(geometry.size.width / pitch)))
                let progressX = CGFloat(progress) * geometry.size.width

                Canvas(rendersAsynchronously: true) { context, size in
                    let usableWidth = min(size.width, CGFloat(count) * pitch)
                    let startX = (size.width - usableWidth) / 2
                    let centerY = size.height / 2
                    let gain = CGFloat(0.86)

                    for index in 0..<count {
                        let sample = samples[min(samples.count - 1, index * samples.count / count)]
                        let height = max(1.5, CGFloat(sample) * size.height * gain)
                        let x = startX + CGFloat(index) * pitch
                        let rect = CGRect(
                            x: x,
                            y: centerY - height / 2,
                            width: 1.7,
                            height: height
                        )
                        let played = x <= progressX
                        let color: Color = played
                            ? JacketTheme.accent.opacity(0.78)
                            : .primary.opacity(0.12)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 1.0, style: .continuous),
                            with: .color(color)
                        )
                    }

                    if player.duration > 0 {
                        let markerPath = Path(
                            ellipseIn: CGRect(
                                x: progressX - 1.6,
                                y: centerY - 1.6,
                                width: 3.2,
                                height: 3.2
                            )
                        )
                        let glowPath = Path(
                            ellipseIn: CGRect(
                                x: progressX - 3.8,
                                y: centerY - 3.8,
                                width: 7.6,
                                height: 7.6
                            )
                        )
                        var line = Path()
                        line.move(to: CGPoint(x: progressX, y: 1))
                        line.addLine(to: CGPoint(x: progressX, y: size.height - 1))
                        context.fill(glowPath, with: .color(JacketTheme.accent.opacity(0.24)))
                        context.stroke(line, with: .color(.primary.opacity(0.42)), lineWidth: 0.65)
                        context.fill(markerPath, with: .color(.primary.opacity(0.95)))
                    }
                }
                .frame(width: geometry.size.width, height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            guard player.duration > 0, geometry.size.width > 0 else { return }
                            let ratio = min(1, max(0, gesture.location.x / geometry.size.width))
                            scrubbingTime = ratio * player.duration
                        }
                        .onEnded { gesture in
                            guard player.duration > 0, geometry.size.width > 0 else { return }
                            let ratio = min(1, max(0, gesture.location.x / geometry.size.width))
                            scrubbingTime = nil
                            player.seek(to: ratio * player.duration)
                        }
                )
            }
            .frame(height: 30)
            .opacity(player.currentTrack == nil ? 0.45 : 1)

            HStack {
                Text(formatTime(currentTime))
                Spacer()
                if player.isLoading {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                        Text((player.preparationStage.isEmpty ? "正在准备" : player.preparationStage)
                             + (player.pendingAutoplay ? "" : " · 就绪后暂停"))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(JacketTheme.accent)
                } else if !player.preparationStage.isEmpty {
                    Text(player.preparationStage + (player.isLoading && !player.pendingAutoplay ? " · 就绪后暂停" : "")).lineLimit(1)
                        .foregroundStyle(JacketTheme.accent)
                } else if let gain = player.analysis?.gainAppliedDb, gain < -0.05 {
                    Text("静态衰减 \(formatDecibels(gain)) dB")
                        .foregroundStyle(JacketTheme.accentWarm)
                } else if let info = player.activeFilterInfo {
                    Text(info.displayName).lineLimit(1)
                        .foregroundStyle(JacketTheme.accent)
                } else {
                    Text(player.currentTrack?.format.uppercased() ?? "波形")
                        .tracking(0.7)
                }
                Spacer()
                Text("-" + formatTime(max(0, player.duration - currentTime)))
            }
            .font(.system(size: 8, weight: .medium, design: .monospaced))
            .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    private var waveform: [Float] {
        if let waveform = player.analysis?.waveform, !waveform.isEmpty {
            return waveform.map { 0.11 + sqrt($0) * 0.89 }
        }
        return (0..<512).map { index in
            let envelope = 0.34 + 0.18 * sin(Double(index) * 0.019)
            let ripple = 0.08 * sin(Double(index) * 0.37)
            return Float(max(0.12, envelope + ripple))
        }
    }
}

private struct PlaylistPopoverView: View {
    @EnvironmentObject private var player: AudioPlayer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: player.playbackMode.systemImage)
                    .foregroundStyle(JacketTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放列表")
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(player.playlist.count) 首 · \(player.playbackMode.title)")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.secondaryText)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 0.7)

            if player.playlist.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Text("播放列表为空")
                        .font(.system(size: 12, weight: .medium))
                    Text("播放任意专辑、艺术家或收藏后，这里会显示当前队列。")
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(player.playlist.indices, id: \.self) { index in
                            let track = player.playlist[index]
                            PlaylistRow(
                                track: track,
                                number: index + 1,
                                isCurrent: player.playlistIndex == index,
                                isPlaying: player.playlistIndex == index && player.isPlaying
                            )
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                }
            }
        }
        .frame(width: 380, height: 430)
        .background(.regularMaterial)
        .tint(JacketTheme.accent)
    }
}

private struct PlaylistRow: View {
    @EnvironmentObject private var player: AudioPlayer
    let track: Track
    let number: Int
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        Button {
            player.play(track, queue: player.playlist)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if isCurrent && isPlaying {
                        Image(systemName: "waveform")
                            .foregroundStyle(JacketTheme.accent)
                    } else {
                        Text("\(number)")
                            .foregroundStyle(isCurrent ? JacketTheme.accent : JacketTheme.tertiaryText)
                    }
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .frame(width: 22, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? JacketTheme.accent : .white)
                        .lineLimit(1)
                    Text("\(track.artist) · \(track.album)")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(formatTime(track.duration))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 42, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCurrent ? JacketTheme.accent.opacity(0.10) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}
