import AppKit
import CryptoKit
import Foundation

/// Content-addressed artwork cache.
///
/// Storing a full cover inside every `Track` made `Library.json` approach a
/// gigabyte for a few thousand files (each track of an album carried an
/// identical copy, base64-encoded). Artwork now lives in its own file, named
/// by the SHA-256 of its bytes, and `Track` only keeps that short identifier.
/// Memory is bounded by a small `NSCache` instead of the whole library.
public enum ArtworkStore {
    /// Upper bound for decoded image bytes kept in memory.
    private static let cacheLimitBytes = 96 * 1024 * 1024

    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = cacheLimitBytes
        cache.countLimit = 512
        return cache
    }()

    private static let fileExtension = "art"

    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent(JacketAppVariant.applicationSupportName, isDirectory: true)
            .appendingPathComponent("Artwork", isDirectory: true)
    }

    /// Hashes the bytes, writes them once, and returns the identifier used by
    /// `Track.artworkID`. Identical covers share a single file and a single
    /// cache entry no matter how many tracks reference them.
    @discardableResult
    public static func ingest(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let identifier = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        let url = fileURL(for: identifier)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                try data.write(to: url, options: .atomic)
            } catch {
                return nil
            }
        }
        return identifier
    }

    /// Returns the artwork bytes for an identifier. A missing file (for
    /// example after the user deleted the cache) simply yields `nil`.
    public static func data(for identifier: String?) -> Data? {
        guard let identifier, !identifier.isEmpty else { return nil }
        if let cached = cache.object(forKey: identifier as NSString) {
            return cached as Data
        }
        guard let data = try? Data(contentsOf: fileURL(for: identifier)) else { return nil }
        cache.setObject(data as NSData, forKey: identifier as NSString, cost: data.count)
        return data
    }

    /// 曲库刷新使用：ID 存在但缓存被删除或数据无法解码时也判定为失效。
    public static func hasReadableImage(for identifier: String?) -> Bool {
        guard let identifier, !identifier.isEmpty else { return false }
        guard let data = data(for: identifier) else { return false }
        return NSImage(data: data) != nil
    }

    /// Decoded image, cached as an object so SwiftUI redraws do not rebuild it.
    public static func image(for identifier: String?) -> NSImage? {
        guard let data = data(for: identifier) else { return nil }
        return NSImage(data: data)
    }

    /// Removes files that no track references any more.
    public static func prune(keeping identifiers: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        guard !files.isEmpty else { return }
        for file in files where file.pathExtension == fileExtension {
            let name = file.deletingPathExtension().lastPathComponent
            guard !identifiers.contains(name) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Total bytes currently held on disk, for the settings/diagnostics UI.
    public static func diskUsageBytes() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.reduce(0) { partial, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return partial + size
        }
    }

    private static func fileURL(for identifier: String) -> URL {
        directory
            .appendingPathComponent(identifier)
            .appendingPathExtension(fileExtension)
    }
}
