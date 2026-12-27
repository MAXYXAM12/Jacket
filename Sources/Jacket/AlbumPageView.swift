import Combine
import JacketCore
import SwiftUI

struct AlbumPageView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var playback: PlaybackFacade
    let album: AlbumGroup
    var backTitle: String = "返回专辑"
    let onBack: () -> Void
    let openArtist: (ArtistGroup) -> Void
    let showTrack: (Track) -> Void

    private struct AlbumSnapshot {
        var tracks: [Track] = []
        var rows: [(offset: Int, element: Track)] = []
        var duration: Double = 0
    }

    @ViewState private var snapshot = AlbumSnapshot()
    private var tracks: [Track] { snapshot.tracks }

    private func refreshAlbum(from libraryTracks: [Track]) {
        let ordered = libraryTracks.filter { $0.albumGroupingKey == album.id }.sorted { lhs, rhs in
            let leftDisc = lhs.discNumber ?? 1
            let rightDisc = rhs.discNumber ?? 1
            if leftDisc != rightDisc { return leftDisc < rightDisc }
            let left = lhs.trackNumber ?? Int.max
            let right = rhs.trackNumber ?? Int.max
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        snapshot = AlbumSnapshot(tracks: ordered, rows: Array(ordered.enumerated()),
                                 duration: ordered.reduce(0) { $0 + $1.duration })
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
                .padding(.bottom, 160)
            }
        }
        .background(JacketTheme.background)
        .onReceive(library.$tracks) { refreshAlbum(from: $0) }
        .onChange(of: album.id) { _, _ in refreshAlbum(from: library.tracks) }
    }

    private var topBar: some View {
        HStack {
            DetailBackButton(title: backTitle, action: onBack)
            Spacer()
        }
        .padding(.leading, 26)
        .padding(.trailing, 22)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private var albumHeader: some View {
        HStack(alignment: .bottom, spacing: 24) {
            ArtworkView(data: album.artworkData, title: album.title, cornerRadius: 8)
                .frame(width: 210, height: 210)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)

            VStack(alignment: .leading, spacing: 9) {
                Text(album.title)
                    .font(.system(size: 30, weight: .bold))
                    .lineLimit(2)
                ArtistLink(name: album.artist, openArtist: openArtist)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(2)
                Text("\(tracks.count) 首曲目 · \(formatTime(snapshot.duration))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.tertiaryText)
                HStack(spacing: 10) {
                    Button {
                        if let first = tracks.first { playback.play(first, queue: tracks) }
                    } label: {
                        Label("播放", systemImage: "play.fill").frame(minWidth: 64)
                    }
                    .buttonStyle(JacketGlassButtonStyle(prominent: true))
                    .handCursor()
                    .disabled(tracks.isEmpty)
                    Button {
                        let shuffled = tracks.shuffled()
                        if let first = shuffled.first { playback.play(first, queue: shuffled) }
                    } label: {
                        Label("随机播放", systemImage: "shuffle").frame(minWidth: 84)
                    }
                    .buttonStyle(JacketGlassButtonStyle())
                    .handCursor()
                    .disabled(tracks.isEmpty)
                }
                .padding(.top, 5)
            }
            Spacer()
        }
    }

    private var trackTable: some View {
        LazyVStack(spacing: 2) {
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

            ForEach(snapshot.rows, id: \.element.id) { index, track in
                AlbumTrackRow(
                    track: track,
                    number: track.trackNumber ?? index + 1,
                    queue: tracks,
                    openArtist: openArtist,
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
    let openArtist: (ArtistGroup) -> Void
    let showTrack: (Track) -> Void
    @ViewState private var hovering = false

    private var isCurrent: Bool {
        playback.currentTrackID == track.id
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
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? JacketTheme.accent : .primary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                ArtistLink(name: track.artist, openArtist: openArtist)
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 12))
                    .foregroundStyle(track.isFavorite ? JacketTheme.accentWarm : JacketTheme.tertiaryText)
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .handCursor()
            Text(formatTime(track.duration))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 52, alignment: .trailing)
                .allowsHitTesting(false)

            Text("\(library.playCount(for: track))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(width: 70, alignment: .trailing)
                .allowsHitTesting(false)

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
                .allowsHitTesting(false)
        }
        .background {
            // Keep transport behind the links so an artist click cannot start playback.
            Button { playback.play(track, queue: queue) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放 " + track.title)
            .handCursor()
        }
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
