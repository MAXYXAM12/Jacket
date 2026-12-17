import JacketCore
import SwiftUI

/// Thin bridge that owns the environment objects the lyrics screen needs, so
/// ContentView itself never has to observe AudioPlayer / AppleMusicSession
/// (observing them there re-rendered every mounted library page on each
/// progress tick). Only this tiny view is invalidated by their updates.
struct LyricsCover: View {
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var appleMusic: AppleMusicSession
    let isPresented: Bool
    let isWeb: Bool
    let onClose: () -> Void

    var body: some View {
        if isPresented {
            LyricsView(isWeb: isWeb, onClose: onClose)
                .environmentObject(player)
                .environmentObject(library)
                .environmentObject(appleMusic)
                .ignoresSafeArea()
                .transition(.opacity)
        }
    }
}
