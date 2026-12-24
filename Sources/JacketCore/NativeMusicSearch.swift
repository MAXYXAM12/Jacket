import Foundation
import MusicKit

/// Native metadata and Apple-provided preview links only.
public enum NativeMusicSearch {
    public static func find(_ term: String) async throws -> [CatalogTrack] {
        guard await MusicAuthorization.request() == .authorized else {
            throw MusicCatalogError.downloadFailed("未获得 Apple Music 授权，请关闭 MusicKit 以使用公开目录。")
        }
        var request = MusicCatalogSearchRequest(term:term,types:[Song.self])
        request.limit = 25
        let result = try await request.response()
        return result.songs.compactMap { song in
            guard let id = Int(song.id.rawValue) else { return nil }
            return CatalogTrack(id:id,title:song.title,artist:song.artistName,
                album:song.albumTitle ?? "",duration:song.duration ?? 0,
                genre:song.genreNames.first ?? "",artworkURL:song.artwork?.url(width:640,height:640),
                previewURL:song.previewAssets?.first?.url,storeURL:song.url)
        }
    }
}
