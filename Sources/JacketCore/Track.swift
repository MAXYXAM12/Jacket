import Foundation

public struct Track: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var path: String
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var genre: String
    public var format: String
    public var duration: Double
    public var sampleRate: Double
    public var bitDepth: Int?
    public var channels: Int
    public var trackNumber: Int?
    public var discNumber: Int?
    /// SHA-256 identifier into `ArtworkStore`; the image bytes themselves are
    /// never stored per track (an album of 12 songs would otherwise keep 12
    /// identical copies in memory and in `Library.json`).
    public var artworkID: String?
    public var isFavorite: Bool
    public var dateAdded: Date

    /// Convenience for the views: resolves through the bounded artwork cache.
    public var artworkData: Data? {
        ArtworkStore.data(for: artworkID)
    }

    public init(
        id: UUID = UUID(),
        path: String,
        title: String,
        artist: String = "未知艺术家",
        album: String = "未知专辑",
        albumArtist: String = "",
        genre: String = "",
        format: String,
        duration: Double = 0,
        sampleRate: Double = 0,
        bitDepth: Int? = nil,
        channels: Int = 2,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        artworkID: String? = nil,
        isFavorite: Bool = false,
        dateAdded: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.format = format
        self.duration = duration
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.artworkID = artworkID
        self.isFavorite = isFavorite
        self.dateAdded = dateAdded
    }

    public var url: URL {
        URL(fileURLWithPath: path)
    }

    public var folderPath: String {
        url.deletingLastPathComponent().path
    }

    public var displayAlbumArtist: String {
        albumArtist.isEmpty ? artist : albumArtist
    }

    /// Album identity prefers the release folder over inconsistent compilation
    /// tags. Explicit CD/Disc subfolders belong to their parent release.
    public var albumGroupingKey: String {
        let title = album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var folder = url.deletingLastPathComponent()
        let discFolder = folder.lastPathComponent.lowercased()
        if discFolder.range(of: #"^(cd|disc|disk)[ _.-]*[0-9]+$"#, options: .regularExpression) != nil {
            folder.deleteLastPathComponent()
        }
        // Keep case-sensitive paths distinct, including on case-sensitive volumes.
        return "\(title.count):\(title)\(folder.standardizedFileURL.path)"
    }

    public var artistNames: [String] {
        let names = [displayAlbumArtist, artist].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public var sourceQuality: String {
        let rate = sampleRate > 0 ? String(format: "%.1f kHz", sampleRate / 1000) : "未知采样率"
        if let bitDepth {
            return "\(format.uppercased()) · \(bitDepth) bit · \(rate)"
        }
        return "\(format.uppercased()) · \(rate)"
    }
}

extension Track: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, path, title, artist, album, albumArtist, genre, format
        case duration, sampleRate, bitDepth, channels, trackNumber, discNumber
        case artworkID, isFavorite, dateAdded
        /// Present only in snapshots written before artwork deduplication.
        case artworkData
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        path = try container.decode(String.self, forKey: .path)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? "未知艺术家"
        album = try container.decodeIfPresent(String.self, forKey: .album) ?? "未知专辑"
        albumArtist = try container.decodeIfPresent(String.self, forKey: .albumArtist) ?? ""
        genre = try container.decodeIfPresent(String.self, forKey: .genre) ?? ""
        format = try container.decodeIfPresent(String.self, forKey: .format) ?? "AUDIO"
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        sampleRate = try container.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 0
        bitDepth = try container.decodeIfPresent(Int.self, forKey: .bitDepth)
        channels = try container.decodeIfPresent(Int.self, forKey: .channels) ?? 2
        trackNumber = try container.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try container.decodeIfPresent(Int.self, forKey: .discNumber)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()

        if let identifier = try container.decodeIfPresent(String.self, forKey: .artworkID),
           !identifier.isEmpty {
            artworkID = identifier
        } else if let legacy = try container.decodeIfPresent(Data.self, forKey: .artworkData) {
            // One-time migration: hash the embedded cover into the shared
            // store. The local `legacy` buffer is released immediately, so a
            // 1 GB snapshot migrates without holding every cover at once.
            artworkID = ArtworkStore.ingest(legacy)
        } else {
            artworkID = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encode(album, forKey: .album)
        try container.encode(albumArtist, forKey: .albumArtist)
        try container.encode(genre, forKey: .genre)
        try container.encode(format, forKey: .format)
        try container.encode(duration, forKey: .duration)
        try container.encode(sampleRate, forKey: .sampleRate)
        try container.encodeIfPresent(bitDepth, forKey: .bitDepth)
        try container.encode(channels, forKey: .channels)
        try container.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try container.encodeIfPresent(discNumber, forKey: .discNumber)
        try container.encodeIfPresent(artworkID, forKey: .artworkID)
        try container.encode(isFavorite, forKey: .isFavorite)
        try container.encode(dateAdded, forKey: .dateAdded)
    }
}

public struct AudioAnalysis: Sendable {
    public var samplePeakDb: Double
    public var truePeakDb: Double
    public var rmsDb: Double
    public var loudnessLufs: Double
    public var crestDb: Double
    /// Recommended static attenuation based on the measured(True) peak.
    public var preGainDb: Double
    /// Actually applied attenuation (0 when gain management is off).
    public var gainAppliedDb: Double
    public var waveform: [Float]

    public init(
        samplePeakDb: Double = -.infinity,
        truePeakDb: Double = -.infinity,
        rmsDb: Double = -.infinity,
        loudnessLufs: Double = -.infinity,
        crestDb: Double = 0,
        preGainDb: Double = 0,
        gainAppliedDb: Double = 0,
        waveform: [Float] = []
    ) {
        self.samplePeakDb = samplePeakDb
        self.truePeakDb = truePeakDb
        self.rmsDb = rmsDb
        self.loudnessLufs = loudnessLufs
        self.crestDb = crestDb
        self.preGainDb = preGainDb
        self.gainAppliedDb = gainAppliedDb
        self.waveform = waveform
    }
}
