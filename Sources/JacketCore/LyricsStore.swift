import AVFoundation
import Foundation

public struct LyricLine: Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let time: Double
    public let text: String

    public init(index: Int, time: Double, text: String) {
        self.index = index
        self.time = time
        self.text = text
    }
}

/// Reads synced lyrics from a sibling `.lrc` file first, then from embedded
/// tag data (`©lyr`, `LYRICS`, `lyrics`). No network access and no third-party
/// parser: a plain LRC reader covers the formats Music.app / Roon write.
public enum LyricsStore {
    public static func load(for track: Track) -> [LyricLine] {
        let url = track.url
        let sidecars = [
            url.deletingPathExtension().appendingPathExtension("lrc"),
            url.deletingPathExtension().appendingPathExtension("LRC")
        ]
        for candidate in sidecars where FileManager.default.fileExists(atPath: candidate.path) {
            if let text = try? String(contentsOf: candidate, encoding: .utf8),
               !parse(text).isEmpty {
                return parse(text)
            }
            if let data = try? Data(contentsOf: candidate),
               let text = String(data: data, encoding: .utf16),
               !parse(text).isEmpty {
                return parse(text)
            }
        }
        let asset = AVAsset(url: url)
        let match = asset.metadata.filter { item in
            isLyricKey((item.key as? String) ?? item.commonKey?.rawValue)
        }
        for item in match {
            if let value = item.stringValue, !parse(value).isEmpty { return parse(value) }
            if let data = item.dataValue,
               let text = String(data: data, encoding: .utf8),
               !parse(text).isEmpty { return parse(text) }
        }
        return []
    }

    private static func isLyricKey(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let key = raw.lowercased()
        return key == "©lyr" || key == "lyr" || key == "lyrics" || key.contains("lyric")
    }

    public static func parse(_ text: String) -> [LyricLine] {
        var entries: [(time: Double, text: String)] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.first == "[" else { continue }
            guard let close = line.firstIndex(of: "]") else { continue }
            let stamp = String(line[line.index(after: line.startIndex)..<close])
            let body = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            // Metadata lines such as [ar:...] / [offset:...] are not lyrics.
            guard let seconds = parseTimestamp(stamp) else { continue }
            let cleaned = stripInlineTimestamps(body)
            entries.append((seconds, cleaned))
        }
        return entries
            .sorted { $0.time < $1.time }
            .enumerated()
            .map { LyricLine(index: $0.offset, time: $0.element.time, text: $0.element.text) }
    }

    private static func parseTimestamp(_ stamp: String) -> Double? {
        let parts = stamp.split(separator: ":")
        guard parts.count >= 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]) else { return nil }
        return minutes * 60 + seconds
    }

    private static func stripInlineTimestamps(_ text: String) -> String {
        var result = text
        while let open = result.firstIndex(of: "["),
              let close = result[result.index(after: open)...].firstIndex(of: "]"),
              parseTimestamp(String(result[result.index(after: open)..<close])) != nil {
            result.removeSubrange(open...close)
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}
