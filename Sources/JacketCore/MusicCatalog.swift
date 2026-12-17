import Foundation

/// One item from the public iTunes / Apple Music catalogue.
///
/// Everything here comes from Apple's public Search API, which is the same
/// data the web player shows: metadata, artwork, a store link and — for most
/// songs — a 30-second preview that is delivered without DRM.
public struct CatalogTrack: Identifiable, Hashable, Sendable {
    public let id: Int
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public let genre: String
    public let artworkURL: URL?
    public let previewURL: URL?
    public let storeURL: URL?

    public init(
        id: Int,
        title: String,
        artist: String,
        album: String,
        duration: Double,
        genre: String,
        artworkURL: URL?,
        previewURL: URL?,
        storeURL: URL?
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.genre = genre
        self.artworkURL = artworkURL
        self.previewURL = previewURL
        self.storeURL = storeURL
    }

    /// Previews are short; the app labels them as such instead of pretending
    /// they are the full track.
    public var isPreviewOnly: Bool { previewURL != nil }

    public var durationText: String {
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

public enum MusicCatalogError: LocalizedError {
    case emptyQuery
    case unsupportedLink
    case noResults
    case badResponse
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyQuery: return "请输入关键词或链接。"
        case .unsupportedLink: return "无法从该链接识别 Apple Music 曲目。"
        case .noResults: return "没有找到匹配的曲目。"
        case .badResponse: return "Apple Music 返回了无法解析的数据。"
        case .downloadFailed(let reason): return "下载失败：\(reason)"
        }
    }
}

public enum MusicCatalog {
    /// Storefronts the picker offers. Apple uses these in the URL path
    /// (`music.apple.com/cn/...`) and in the API `country` parameter.
    public static let storefronts: [(code: String, name: String)] = [
        ("cn", "中国大陆"),
        ("hk", "中国香港"),
        ("tw", "中国台湾"),
        ("jp", "日本"),
        ("us", "美国"),
        ("gb", "英国")
    ]

    // MARK: - Search / lookup

    public static func search(
        term: String,
        country: String = "cn",
        limit: Int = 30
    ) async throws -> [CatalogTrack] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MusicCatalogError.emptyQuery }
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        return try await request(components.url!)
    }

    /// A result plus the storefront that actually had it. The China
    /// storefront answers searches with an empty catalogue, so the app walks a
    /// short list of storefronts instead of showing "no results" for perfectly
    /// valid queries.
    public struct SearchOutcome: Sendable {
        public let tracks: [CatalogTrack]
        public let storefront: String
    }

    public static func searchAcrossStorefronts(
        term: String,
        preferred: String = "cn",
        limit: Int = 30
    ) async throws -> SearchOutcome {
        for code in storefrontOrder(preferred) {
            if let tracks = try? await search(term: term, country: code, limit: limit),
               !tracks.isEmpty {
                return SearchOutcome(tracks: tracks, storefront: code)
            }
        }
        return SearchOutcome(tracks: [], storefront: preferred)
    }

    /// Resolves an Apple Music share link (song or album) into catalogue
    /// tracks. Album links return every song the storefront returns for it.
    public static func lookup(
        appleMusicURL: URL,
        country: String? = nil
    ) async throws -> [CatalogTrack] {
        guard let storeID = storeID(fromAppleMusicURL: appleMusicURL) else {
            throw MusicCatalogError.unsupportedLink
        }
        let preferred = country ?? storefront(in: appleMusicURL) ?? "cn"
        for code in storefrontOrder(preferred) {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [
                URLQueryItem(name: "id", value: String(storeID)),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "country", value: code)
            ]
            if let tracks = try? await request(components.url!), !tracks.isEmpty {
                return tracks
            }
        }
        throw MusicCatalogError.noResults
    }

    /// Preferred storefront first, then the rest (China's storefront currently
    /// returns an empty catalogue through the public search endpoint).
    public static func storefrontOrder(_ preferred: String) -> [String] {
        var order = [preferred]
        for item in storefronts where !order.contains(item.code) {
            order.append(item.code)
        }
        return order
    }

    /// Extracts the numeric store id from an Apple Music URL. Song links carry
    /// the id in `?i=`, album links in the last path component.
    public static func storeID(fromAppleMusicURL url: URL) -> Int? {
        guard let host = url.host?.lowercased(), host.hasSuffix("music.apple.com") else {
            return nil
        }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let value = items.first(where: { $0.name == "i" })?.value,
           let id = Int(value) {
            return id
        }
        return url.pathComponents.compactMap { Int($0) }.last
    }

    public static func storefront(in url: URL) -> String? {
        guard let host = url.host?.lowercased(), host.hasSuffix("music.apple.com") else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" }
        guard let first = components.first, first.count == 2 else { return nil }
        return first.lowercased()
    }

    public static func isAppleMusicLink(_ url: URL) -> Bool {
        url.host?.lowercased().hasSuffix("music.apple.com") ?? false
    }

    // MARK: - Download

    public static var downloadsDirectory: URL {
        let base = FileManager.default
            .urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jacket Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Downloads a preview (or any direct audio URL) into `directory` and
    /// returns the saved file. No account, token or decryption is involved:
    /// the URL is served publicly, byte for byte.
    @discardableResult
    public static func download(
        from url: URL,
        suggestedName: String,
        to directory: URL = downloadsDirectory
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (temporary, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MusicCatalogError.downloadFailed("HTTP \(http.statusCode)")
        }
        let extensionName = fileExtension(
            mimeType: response.mimeType,
            sourceURL: url,
            fallback: "m4a"
        )
        let base = sanitize(suggestedName)
        var destination = directory.appendingPathComponent(base).appendingPathExtension(extensionName)
        var counter = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory
                .appendingPathComponent("\(base) \(counter)")
                .appendingPathExtension(extensionName)
            counter += 1
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func fileExtension(
        mimeType: String?,
        sourceURL: URL,
        fallback: String
    ) -> String {
        switch mimeType?.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/aac", "audio/m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default:
            let ext = sourceURL.pathExtension.lowercased()
            let known = ["m4a", "mp3", "flac", "wav", "aiff", "aif", "alac", "caf"]
            return known.contains(ext) ? ext : fallback
        }
    }

    public static func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = name
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Apple Music Preview" : String(cleaned.prefix(120))
    }

    // MARK: - Networking

    private struct Response: Decodable {
        struct Item: Decodable {
            let wrapperType: String?
            let kind: String?
            let trackId: Int?
            let trackName: String?
            let artistName: String?
            let collectionName: String?
            let trackTimeMillis: Int?
            let primaryGenreName: String?
            let artworkUrl100: String?
            let previewUrl: String?
            let trackViewUrl: String?
        }

        let resultCount: Int
        let results: [Item]
    }

    private static func request(_ url: URL) async throws -> [CatalogTrack] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Jacket/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw MusicCatalogError.badResponse
        }
        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw MusicCatalogError.badResponse
        }
        return decoded.results.compactMap { item in
            guard item.wrapperType == "track" || item.kind == "song",
                  let id = item.trackId,
                  let title = item.trackName else { return nil }
            return CatalogTrack(
                id: id,
                title: title,
                artist: item.artistName ?? "未知艺术家",
                album: item.collectionName ?? "",
                duration: Double(item.trackTimeMillis ?? 0) / 1000,
                genre: item.primaryGenreName ?? "",
                artworkURL: item.artworkUrl100
                    .flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "300x300bb")) },
                previewURL: item.previewUrl.flatMap(URL.init(string:)),
                storeURL: item.trackViewUrl.flatMap(URL.init(string:))
            )
        }
    }
}
