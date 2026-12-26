import AppKit
import AVFoundation
import Foundation
import ImageIO

/// Cheap fingerprint used by the periodic library refresh. Reading two
/// resource values is orders of magnitude faster than decoding tags for every
/// file, so a 60 s tick stays silent unless a file was really added, removed
/// or rewritten.
public struct FileSignature: Codable, Equatable, Sendable {
    public var modified: Date
    public var size: Int64
    public var identity: String?

    public init(modified: Date, size: Int64, identity: String? = nil) {
        self.modified = modified
        self.size = size
        self.identity = identity
    }
}

public enum LibraryScanner {
    public static let supportedExtensions: Set<String> = [
        "aac", "aif", "aiff", "alac", "caf", "flac", "m4a", "mp3", "mp4", "wav"
    ]

    public static func audioFiles(in folder: URL) -> [URL] {
        inventory(in: folder).files
    }

    /// A failed walk is not evidence of deletion (offline volumes, permissions).
    static func inventory(in folder: URL) -> (files: [URL], complete: Bool) {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return ([], false)
        }
        var complete = true
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in complete = false; return true }
        ) else {
            return ([], false)
        }

        var files: [URL] = []
        for case let fileURL as URL in enumerator {
            guard supportedExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]) else {
                complete = false
                continue
            }
            guard values.isRegularFile == true else { continue }
            files.append(fileURL)
        }
        return (files, complete)
    }

    public static func signature(for url: URL) -> FileSignature? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let identity: String?
        if let device = attributes?[.systemNumber] as? NSNumber,
           let inode = attributes?[.systemFileNumber] as? NSNumber,
           let birth = attributes?[.creationDate] as? Date, inode.uint64Value != 0 {
            identity = "\(device):\(inode):\(birth.timeIntervalSinceReferenceDate)"
        } else { identity = nil }
        return FileSignature(modified: modified, size: Int64(values.fileSize ?? 0), identity: identity)
    }

    public static func scan(folder: URL) -> [Track] {
        scan(files: audioFiles(in: folder))
    }

    public static func scan(files: [URL]) -> [Track] {
        var result: [Track] = []
        result.reserveCapacity(files.count)
        for url in files where supportedExtensions.contains(url.pathExtension.lowercased()) {
            // Cover validation decodes full-size images. On a background queue
            // those autoreleased Core Graphics objects otherwise accumulate
            // until the whole scan finishes (measured several GB).
            let track = autoreleasepool(invoking: { makeTrack(from: url) })
            result.append(track)
        }
        return result.sorted { lhs, rhs in
            let artistOrder = lhs.displayAlbumArtist.localizedStandardCompare(rhs.displayAlbumArtist)
            if artistOrder != .orderedSame { return artistOrder == .orderedAscending }
            let albumOrder = lhs.album.localizedStandardCompare(rhs.album)
            if albumOrder != .orderedSame { return albumOrder == .orderedAscending }
            let leftDisc = lhs.discNumber ?? 1
            let rightDisc = rhs.discNumber ?? 1
            if leftDisc != rightDisc { return leftDisc < rightDisc }
            let leftTrack = lhs.trackNumber ?? Int.max
            let rightTrack = rhs.trackNumber ?? Int.max
            if leftTrack != rightTrack { return leftTrack < rightTrack }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private static func makeTrack(from url: URL) -> Track {
        let asset = AVURLAsset(url: url)
        let metadata = asset.metadata

        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let folderName = url.deletingLastPathComponent().lastPathComponent
        let title = firstMetadata(["title", "tit2", "nam", "tracktitle", "songname"], in: metadata)
            ?? fallbackTitle
        let artist = firstMetadata(["artist", "tpe1", "art", "author", "performer"], in: metadata)
            ?? "未知艺术家"
        // Some containers expose no album tag at all; the containing folder is
        // a much better label than "未知专辑" and keeps covers grouping together.
        let album = firstMetadata(["album", "talb", "alb", "albumtitle"], in: metadata)
            ?? (folderName.isEmpty ? "未知专辑" : folderName)
        let albumArtist = firstMetadata(
            ["albumartist", "aart", "tpe2", "band", "albuminterpret"],
            in: metadata
        ) ?? ""
        let genre = firstMetadata(["genre", "tcon", "gen"], in: metadata) ?? ""
        let trackNumber = trackNumber(in: metadata)
        let discNumber = discNumber(in: metadata)
        let artwork = findArtwork(in: metadata) ?? folderArtwork(for: url).flatMap(optimizedArtwork)

        var duration = asset.duration.seconds
        var sampleRate: Double = 0
        var bitDepth: Int?
        var channels = 2

        if let file = try? AVAudioFile(forReading: url) {
            let rate = file.processingFormat.sampleRate
            if rate > 0 {
                duration = Double(file.length) / rate
                sampleRate = rate
            }
            channels = Int(file.processingFormat.channelCount)
            bitDepth = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int
        }

        if !duration.isFinite || duration < 0 {
            duration = 0
        }

        return Track(
            path: url.path,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: genre,
            format: url.pathExtension.uppercased(),
            duration: duration,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            trackNumber: trackNumber,
            discNumber: discNumber,
            artworkID: artwork.flatMap(ArtworkStore.ingest)
        )
    }

    private static func leadingInteger(_ value: String) -> Int? {
        let head = value.split(separator: "/").first ?? value.prefix(value.count)
        let digits = head.prefix(while: { $0.isNumber })
        return digits.isEmpty ? Int(head.trimmingCharacters(in: .whitespaces)) : Int(digits)
    }

    /// Track numbers arrive as text ("3/12" in ID3) or as an MP4 `trkn` atom
    /// (8 bytes with the number in bytes 2–3). Reading only `stringValue`
    /// left every MP4/M4A track with `nil`, which made the library look
    /// incomplete and triggered a full rescan on every launch.
    private static func trackNumber(in metadata: [AVMetadataItem]) -> Int? {
        if let text = firstMetadata(
            ["tracknumber", "trck", "trk", "trackno"],
            in: metadata
        ), let value = leadingInteger(text) {
            return value
        }
        return binaryIndex(in: metadata, keys: ["trkn", "trk", "tracknumber"])
    }

    private static func discNumber(in metadata: [AVMetadataItem]) -> Int? {
        if let text = firstMetadata(
            ["discnumber", "tpos", "disc", "disk"],
            in: metadata
        ), let value = leadingInteger(text) {
            return value
        }
        return binaryIndex(in: metadata, keys: ["disk", "disc", "tpos"])
    }

    private static func binaryIndex(in metadata: [AVMetadataItem], keys: [String]) -> Int? {
        for item in metadata {
            let itemKeyList = itemKeys(item)
            guard itemKeyList.contains(where: { key in
                keys.contains(where: { key.hasSuffix($0) })
            }) else { continue }
            if let number = item.numberValue, number.intValue > 0 {
                return number.intValue
            }
            if let data = item.dataValue, data.count >= 4 {
                let bytes = [UInt8](data)
                let value = Int(bytes[2]) << 8 | Int(bytes[3])
                if value > 0 { return value }
            }
        }
        return nil
    }

    /// Normalises the many key spellings used by ID3, Vorbis comments, MP4
    /// iTunes atoms and AVMetadata common keys into one comparable token.
    private static func normalizeKey(_ raw: String) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "/")
            .last
            .map { token in
                token.unicodeScalars
                    .filter { CharacterSet.alphanumerics.contains($0) }
                    .map { Character($0) }
                    .reduce(into: "") { $0.append($1) }
            } ?? ""
    }

    private static func itemKeys(_ item: AVMetadataItem) -> [String] {
        var raw: [String] = []
        if let identifier = item.identifier?.rawValue { raw.append(identifier) }
        if let common = item.commonKey?.rawValue { raw.append(common) }
        if let key = item.key as? String { raw.append(key) }
        if let key = item.key as? NSNumber { raw.append(key.stringValue) }
        return raw.map(normalizeKey).filter { !$0.isEmpty }
    }

    private static func firstMetadata(
        _ candidates: [String],
        in metadata: [AVMetadataItem]
    ) -> String? {
        let wanted = candidates.map(normalizeKey)
        // Exact key match first, then a suffix match for vendor-prefixed keys.
        for item in metadata {
            let keys = itemKeys(item)
            guard keys.contains(where: { key in wanted.contains(key) }) else { continue }
            if let value = metadataText(item), !value.isEmpty { return value }
        }
        for item in metadata {
            let keys = itemKeys(item)
            guard keys.contains(where: { key in wanted.contains(where: { key.hasSuffix($0) }) }) else { continue }
            if let value = metadataText(item), !value.isEmpty { return value }
        }
        return nil
    }

    private static func metadataText(_ item: AVMetadataItem) -> String? {
        if let text = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        if let value = item.value as? String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        // ID3 / MP4 frequently expose numeric tags as NSNumber instead of text.
        if let number = item.numberValue {
            return number.stringValue
        }
        if let data = item.dataValue, let decoded = String(data: data, encoding: .utf8) {
            let filtered = decoded.unicodeScalars
                .filter { $0.value >= 32 || $0.value == 9 }
                .map { Character($0) }
                .reduce(into: "") { $0.append($1) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !filtered.isEmpty { return filtered }
        }
        return nil
    }

    private static func findArtwork(in metadata: [AVMetadataItem]) -> Data? {
        let commonItems = AVMetadataItem.metadataItems(
            from: metadata,
            filteredByIdentifier: AVMetadataIdentifier(rawValue: "common/artwork")
        )
        for item in commonItems {
            if let data = artworkPayload(item), isDecodableImage(data) {
                return optimizedArtwork(data)
            }
        }
        let artworkKeys = ["artwork", "apic", "covr", "picture", "coverart", "albumart"]
        for item in metadata {
            let keys = itemKeys(item)
            guard keys.contains(where: { key in
                artworkKeys.contains(where: { key.contains($0) })
            }), let data = artworkPayload(item), isDecodableImage(data) else { continue }
            return optimizedArtwork(data)
        }
        // FLAC / Vorbis often store the picture block without a recognised key.
        for item in metadata {
            if let data = artworkPayload(item), data.count > 256, isDecodableImage(data) {
                return optimizedArtwork(data)
            }
        }
        return nil
    }

    /// 某些 ID3 / Vorbis 项只在 value 中暴露 NSData，dataValue 会为 nil。
    private static func artworkPayload(_ item: AVMetadataItem) -> Data? {
        if let data = item.dataValue { return data }
        if let data = item.value as? Data { return data }
        if let data = item.value as? NSData { return data as Data }
        return nil
    }

    private static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static func folderArtwork(for url: URL) -> Data? {
        let folder = url.deletingLastPathComponent()
        let names = [
            "cover.jpg", "Cover.jpg", "folder.jpg", "Folder.jpg", "front.jpg",
            "Front.jpg", "cover.png", "folder.png", "artwork.jpg", "AlbumArtwork.jpg"
        ]
        for name in names {
            let candidate = folder.appendingPathComponent(name)
            if let data = try? Data(contentsOf: candidate), isDecodableImage(data) {
                return data
            }
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        ) else { return nil }
        for file in contents where ["jpg", "jpeg", "png", "webp"].contains(file.pathExtension.lowercased()) {
            let base = file.deletingPathExtension().lastPathComponent.lowercased()
            guard ["cover", "folder", "front", "artwork", "albumart", "album"].contains(base),
                  let data = try? Data(contentsOf: file), isDecodableImage(data) else { continue }
            return data
        }
        return nil
    }

    /// Downscales embedded covers to 640 px and re-encodes them as JPEG. The
    /// previous AppKit-only path silently fell back to the original bytes for
    /// several formats, which is why single covers reached 1.7 MB. ImageIO
    /// handles every container AVFoundation can read.
    private static func optimizedArtwork(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return data
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return data
        }
        let bitmap = NSBitmapImageRep(cgImage: thumbnail)
        guard let jpeg = bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.82]
        ) else {
            return data
        }
        // 始终统一为 JPEG：WebP / TIFF 等即使能被 ImageIO 读取，也未必能
        // 被所有运行环境的 NSImage 解码；不要因 JPEG 更大而保留原格式。
        return jpeg
    }
}
