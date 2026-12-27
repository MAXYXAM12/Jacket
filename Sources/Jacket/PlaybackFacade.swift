import Combine
import JacketCore
import SwiftUI

/// A narrow playback interface for library views. It intentionally does not publish
/// currentTime, so progress updates never re-render large track collections.
@MainActor
final class PlaybackFacade: ObservableObject {
    @Published private(set) var currentTrackID: UUID?
    @Published private(set) var isPlaying = false

    let player: AudioPlayer
    let spatialExport = SpatialExportPanel()
    private var cancellables = Set<AnyCancellable>()

    init() {
        let player = AudioPlayer()
        self.player = player
        player.$currentTrack
            .map { $0?.id }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .assign(to: &$currentTrackID)
        player.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .assign(to: &$isPlaying)
    }

    func play(_ track: Track, queue: [Track]) {
        player.play(track, queue: queue)
    }

    func togglePlay() {
        player.togglePlay()
    }

    func next() {
        player.next()
    }

    func previous() {
        player.previous()
    }

    func stop() {
        player.stop()
    }
}
