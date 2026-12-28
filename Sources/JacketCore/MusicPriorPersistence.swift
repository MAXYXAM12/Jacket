import CryptoKit
import Foundation

/// B3 disk persistence for Music Understanding activity curves. Key includes
/// standardized path, byte size, modification time and format version; never
/// stores PCM. Directory is injectable so tests and callers never touch the
/// real user cache unless explicitly enabled.
public final class MusicPriorDiskCache: @unchecked Sendable {
    public static let formatVersion = "music-guidance-v1"
    public let directory: URL
    private let fileManager = FileManager.default

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = base.appendingPathComponent("Jacket/MusicPrior", isDirectory: true)
        }
    }

    public func key(for url: URL) -> String? {
        let std = url.standardizedFileURL
        guard let values = try? std.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        let raw = "\(std.path)|\(size)|\(String(format: "%.6f", date.timeIntervalSince1970))|\(Self.formatVersion)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent("\(key).json", isDirectory: false)
    }

    public func load(for url: URL) -> MusicGuidance? {
        guard let key = key(for: url) else { return nil }
        return load(key: key)
    }

    public func load(key: String) -> MusicGuidance? {
        guard let data = try? Data(contentsOf: fileURL(forKey: key)),
              let music = try? JSONDecoder().decode(MusicGuidance.self, from: data) else { return nil }
        return music
    }

    @discardableResult
    public func store(_ music: MusicGuidance, for url: URL) -> Bool {
        guard let key = key(for: url) else { return false }
        return store(music, key: key)
    }

    @discardableResult
    public func store(_ music: MusicGuidance, key: String) -> Bool {
        guard !music.vocal.isEmpty || !music.drum.isEmpty || !music.bass.isEmpty else { return false }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(music)
            try data.write(to: fileURL(forKey: key), options: .atomic)
            return true
        } catch { return false }
    }

    /// Deterministic key derivation independent of file I/O for tests and cache auditing.
    public static func makeKey(path: String, size: Int, mtime: Double, version: String = formatVersion) -> String {
        let raw = "\(path)|\(size)|\(String(format: "%.6f", mtime))|\(version)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Fixed-media-time transition curve for non-blocking Music Understanding
/// blending. Pure function of `t` and fixed `blendStart`, never of machine load.
public enum MusicPriorBlender {
    public static let transitionSeconds = 2.0

    public static func weight(atMediaTime t: Double, blendStart: Double,
                              duration: Double = transitionSeconds) -> Double {
        guard t.isFinite, blendStart.isFinite, t > blendStart else { return 0 }
        let u = min(1, max(0, (t - blendStart)/max(1e-3, duration)))
        return 0.5 - 0.5*cos(.pi*u)
    }
}
