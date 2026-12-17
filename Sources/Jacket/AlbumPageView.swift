import JacketCore
import SwiftUI

struct AlbumPageView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let album: AlbumGroup
    var backTitle: String = "返回专辑"
    let onBack: () -> Void
    let showTrack: (Track) -> Void

    private var tracks: [Track] {
        let live = album.tracks.map { snapshot in
            library.tracks.first(where: { $0.id == snapshot.id }) ?? snapshot
        }
        return live.sorted { lhs, rhs in
            let leftDisc = lhs.discNumber ?? 1
            let rightDisc = rhs.discNumber ?? 1
            if leftDisc != rightDisc { return leftDisc < rightDisc }
            let left = lhs.trackNumber ?? Int.max
            let right = rhs.trackNumber ?? Int.max
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    albumHeader
                    trackTable
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 32)
            }
        }
        .background(JacketTheme.background)
    }

    private var topBar: some View {
        HStack {
            DetailBackButton(title: backTitle, action: onBack)
            Spacer()
            Text("专辑")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(JacketTheme.tertiaryText)
        }
        // The hidden titlebar leaves the traffic lights at y≈14. Lift the
        // 36 pt back control so its centre sits on that same line.
        .padding(.horizontal, 22)
        .padding(.top, -8)
    }

    private var albumHeader: some View {
        HStack(alignment: .bottom, spacing: 24) {
            ArtworkView(data: album.artworkData, title: album.title, cornerRadius: 20)
                .frame(width: 190, height: 190)
                .shadow(color: .black.opacity(0.35), radius: 26, y: 12)

            VStack(alignment: .leading, spacing: 9) {
                Text("ALBUM")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.7)
                    .foregroundStyle(JacketTheme.accent)
                Text(album.title)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .lineLimit(2)
                Text(album.artist)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(JacketTheme.secondaryText)
                Text("\(tracks.count) 首曲目 · \(formatTime(tracks.reduce(0) { $0 + $1.duration }))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.tertiaryText)
                Button {
                    if let first = tracks.first {
                        playback.play(first, queue: tracks)
                    }
                } label: {
                    Label("播放", systemImage: "play.fill")
                        .padding(.horizontal, 12)
                }
                .buttonStyle(.borderedProminent)
                .handCursor()
                .disabled(tracks.isEmpty)
                .padding(.top, 4)
            }
            Spacer()
        }
    }

    private var trackTable: some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                Text("#").frame(width: 30, alignment: .leading)
                Text("曲名").frame(maxWidth: .infinity, alignment: .leading)
                Text("").frame(width: 30)
                Text("时长").frame(width: 52, alignment: .trailing)
                Text("播放次数").frame(width: 70, alignment: .trailing)
                Text("").frame(width: 26)
            }
            .font(.system(size: 9, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(JacketTheme.tertiaryText)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                AlbumTrackRow(
                    track: track,
                    number: track.trackNumber ?? index + 1,
                    queue: tracks,
                    playCount: library.playCount(for: track),
                    showTrack: showTrack
                )
            }
        }
    }
}

private struct AlbumTrackRow: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let track: Track
    let number: Int
    let queue: [Track]
    let playCount: Int
    let showTrack: (Track) -> Void
    @ViewState private var hovering = false

    private var isCurrent: Bool {
        playback.currentTrackID == track.id
    }

    private var liveFavorite: Bool {
        library.tracks.first(where: { $0.id == track.id })?.isFavorite ?? track.isFavorite
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isCurrent && playback.isPlaying {
                    Image(systemName: "waveform")
                } else {
                    Text("\(number)")
                }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(isCurrent ? JacketTheme.accent : JacketTheme.tertiaryText)
            .frame(width: 30, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? JacketTheme.accent : .white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: liveFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 12))
                    .foregroundStyle(liveFavorite ? JacketTheme.accentWarm : JacketTheme.tertiaryText)
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            Text(formatTime(track.duration))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 52, alignment: .trailing)

            Text("\(playCount)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(width: 70, alignment: .trailing)

            Button {
                showTrack(track)
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isCurrent ? JacketTheme.accent.opacity(0.09) : (hovering ? .white.opacity(0.045) : .clear))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            playback.play(track, queue: queue)
        }
        .handCursor()
        .onHover { hovering = $0 }
    }
}
