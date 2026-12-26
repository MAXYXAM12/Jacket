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
        var offset = 0.0
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            if line.lowercased().hasPrefix("[offset:"), line.contains("]"),
               let milliseconds = Double(line.dropFirst(8).prefix { $0 != "]" }), milliseconds.isFinite {
                offset = milliseconds / 1000
                continue
            }
            var stamps: [Double] = []
            while line.first == "[", let close = line.firstIndex(of: "]"),
                  let seconds = parseTimestamp(String(line[line.index(after: line.startIndex)..<close])) {
                stamps.append(seconds)
                line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            let cleaned = stripInlineTimestamps(line)
            entries.append(contentsOf: stamps.map { ($0, cleaned) })
        }
        return entries.enumerated()
            .sorted { lhs, rhs in
                lhs.element.time == rhs.element.time ? lhs.offset < rhs.offset : lhs.element.time < rhs.element.time
            }
            .enumerated()
            .map { LyricLine(index: $0.offset, time: max(0, $0.element.element.time + offset), text: $0.element.element.text) }
    }

    private static func parseTimestamp(_ stamp: String) -> Double? {
        let parts = stamp.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let minutes = Double(parts[0]), minutes.isFinite, minutes >= 0, minutes.rounded() == minutes,
              let seconds = Double(parts[1]), seconds.isFinite, seconds >= 0, seconds < 60,
              (minutes * 60 + seconds).isFinite else { return nil }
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
