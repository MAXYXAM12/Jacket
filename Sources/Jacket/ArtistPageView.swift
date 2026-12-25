import JacketCore
import SwiftUI

struct ArtistPageView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let artist: ArtistGroup
    let backTitle: String
    let onBack: () -> Void
    let openAlbum: (AlbumGroup) -> Void
    let showTrack: (Track) -> Void

    private var tracks: [Track] {
        artist.tracks.map { snapshot in
            library.tracks.first(where: { $0.id == snapshot.id }) ?? snapshot
        }
    }

    private var albumCount: Int {
        Set(tracks.map(\.albumGroupingKey)).count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    artistHeader
                    trackTable
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 160)
            }
        }
        .background(JacketTheme.background)
    }

    private var topBar: some View {
        HStack {
            DetailBackButton(title: backTitle, action: onBack)
            Spacer()
            Text("艺术家")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(JacketTheme.tertiaryText)
        }
        .padding(.leading, 26)
        .padding(.trailing, 22)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private var artistHeader: some View {
        HStack(alignment: .bottom, spacing: 24) {
            ArtworkView(data: artist.artworkData, title: artist.name, cornerRadius: 20)
                .frame(width: 190, height: 190)
                .shadow(color: .black.opacity(0.35), radius: 26, y: 12)

            VStack(alignment: .leading, spacing: 9) {
                Text("ARTIST")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.7)
                    .foregroundStyle(JacketTheme.accent)
                Text(artist.name)
                    .font(.system(size: 30, weight: .bold))
                    .lineLimit(2)
                Text("\(albumCount) 张专辑 · \(tracks.count) 首曲目")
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
                .buttonStyle(JacketGlassButtonStyle(prominent: true))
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
                Text("专辑").frame(width: 185, alignment: .leading)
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
                ArtistTrackRow(
                    track: track,
                    number: index + 1,
                    queue: tracks,
                    playCount: library.playCount(for: track),
                    openAlbum: { openAlbumGroup(for: track) },
                    showTrack: showTrack
                )
            }
        }
    }

    private func openAlbumGroup(for track: Track) {
        let album = makeAlbums(from: library.tracks)
            .first(where: { $0.id == track.albumGroupingKey })
            ?? makeAlbums(from: tracks).first(where: { $0.id == track.albumGroupingKey })
        if let album {
            openAlbum(album)
        }
    }
}

private struct ArtistTrackRow: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let track: Track
    let number: Int
    let queue: [Track]
    let playCount: Int
    let openAlbum: () -> Void
    let showTrack: (Track) -> Void
    @ViewState private var hovering = false
    @ViewState private var albumLinkHovering = false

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

            Button {
                playback.play(track, queue: queue)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? JacketTheme.accent : .primary)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            Button {
                openAlbum()
            } label: {
                Text(track.album)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(albumLinkHovering ? JacketTheme.accent : JacketTheme.secondaryText)
                    .underline(albumLinkHovering, color: albumLinkHovering ? JacketTheme.accent : .clear)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            .onHover { hovering in
                albumLinkHovering = hovering
            }
            .help("打开专辑")
            .frame(width: 185, alignment: .leading)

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
                .fill(isCurrent ? JacketTheme.accent.opacity(0.09) : (hovering ? .primary.opacity(0.035) : .clear))
        }
        .onHover { hovering = $0 }
    }
}
