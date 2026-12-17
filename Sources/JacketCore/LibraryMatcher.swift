import Foundation

/// One side of a match: what the Apple Music web player says is playing right
/// now. `title`/`artist` come from `navigator.mediaSession.metadata`, `duration`
/// from the `<audio>` element. All of them are uncontrolled strings, so the
/// matcher has to tolerate the several ways the same recording gets spelled.
public struct TrackQuery: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// Seconds. `0` means "unknown", which makes the duration test neutral
    /// instead of decisive.
    public var duration: Double

    public init(title: String, artist: String = "", album: String = "", duration: Double = 0) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }
}

public struct TrackMatch: Sendable {
    public var track: Track
    public var score: Double
    public var titleScore: Double
    public var artistScore: Double
    public var durationScore: Double

    /// True when the song is confidently the same recording, not merely the
    /// same words. Used by the UI to decide whether taking over is safe.
    public var isConfident: Bool {
        titleScore >= 0.9 ? score >= 0.78 : score >= 0.84
    }
}

/// Scores a web-player track against the local library.
///
/// The hard part is not the comparison, it is normalisation. Apple Music titles
/// carry `(feat. …)`, `- Single`, `(2011 Remaster)`, full-width punctuation and
/// inconsistent casing, and the local files carry a different subset of those
/// on the same recording. So both sides go through the same pipeline —
/// compatibility-normalise, drop bracketed qualifiers, cut a feature credit,
/// drop a version suffix, then keep only alphanumerics — and only then are they
/// compared.
public struct LibraryMatcher: Sendable {
    private struct Entry: Sendable {
        let track: Track
        let title: TitleKey
        let artist: TitleKey
        let albumArtist: TitleKey
    }

    private struct TitleKey: Sendable {
        let compact: String
        let bigrams: Set<String>

        var isEmpty: Bool { compact.isEmpty }
    }

    private let entries: [Entry]

    public init(tracks: [Track]) {
        entries = tracks.map { track in
            Entry(
                track: track,
                title: Self.key(track.title),
                artist: Self.key(track.artist),
                albumArtist: Self.key(track.albumArtist)
            )
        }
    }

    public var count: Int { entries.count }

    // MARK: - Lookup

    public func bestMatch(for query: TrackQuery) -> TrackMatch? {
        candidates(for: query, limit: 1).first
    }

    public func candidates(for query: TrackQuery, limit: Int = 5) -> [TrackMatch] {
        let queryTitle = Self.key(query.title)
        guard !queryTitle.isEmpty else { return [] }
        let queryArtist = Self.key(query.artist)

        var scored: [TrackMatch] = []
        scored.reserveCapacity(8)

        for entry in entries {
            let title = Self.titleScore(queryTitle, entry.title)
            // A weak title can never be rescued by artist or length: a different
            // song with the same duration is still a different song.
            guard title >= 0.62 else { continue }

            let artist = max(
                Self.nameScore(queryArtist, entry.artist),
                Self.nameScore(queryArtist, entry.albumArtist)
            )
            let duration = Self.durationScore(query.duration, entry.track.duration)
            let score = 0.50 * title + 0.20 * artist + 0.30 * duration

            guard title >= 0.70, score >= 0.64 else { continue }
            scored.append(TrackMatch(
                track: entry.track,
                score: score,
                titleScore: title,
                artistScore: artist,
                durationScore: duration
            ))
        }

        return scored
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
                // Same song on several albums: prefer the one the file names
                // suggest is the album version over a live/karaoke cut.
                return lhs.track.duration < rhs.track.duration
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Track index lookup by exact normalised title, for callers that want to
    /// know whether *anything* with that name exists without ranking.
    public func exactTitleMatches(_ title: String) -> [Track] {
        let key = Self.key(title).compact
        guard !key.isEmpty else { return [] }
        return entries.filter { $0.title.compact == key }.map(\.track)
    }

    // MARK: - Scoring

    private static func titleScore(_ lhs: TitleKey, _ rhs: TitleKey) -> Double {
        if lhs.compact == rhs.compact { return 1 }
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }

        let short = lhs.compact.count <= rhs.compact.count ? lhs.compact : rhs.compact
        let long = lhs.compact.count <= rhs.compact.count ? rhs.compact : lhs.compact
        if short.count >= 4, long.contains(short) {
            // "Song" vs "Song (Live at Budokan)" after the qualifier strip is
            // usually the same recording; how much extra text there was decides
            // how much to trust it.
            let ratio = Double(short.count) / Double(long.count)
            return 0.74 + 0.20 * ratio
        }
        return dice(lhs.bigrams, rhs.bigrams) * 0.85
    }

    private static func nameScore(_ lhs: TitleKey, _ rhs: TitleKey) -> Double {
        if lhs.compact.isEmpty || rhs.compact.isEmpty { return 0.5 }
        if lhs.compact == rhs.compact { return 1 }
        let short = lhs.compact.count <= rhs.compact.count ? lhs.compact : rhs.compact
        let long = lhs.compact.count <= rhs.compact.count ? rhs.compact : lhs.compact
        if short.count >= 2, long.contains(short) { return 0.92 }
        return dice(lhs.bigrams, rhs.bigrams) * 0.9
    }

    static func durationScore(_ lhs: Double, _ rhs: Double) -> Double {
        // Apple and local copies routinely differ by a second or two of lead-in
        // silence, so treat anything inside 5 s as a full match and refuse to
        // call a 30 s difference a match at all.
        guard lhs > 1, rhs > 1 else { return 0.5 }
        let delta = abs(lhs - rhs)
        return max(0, 1 - delta / 5.0)
    }

    static func dice(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let shared = lhs.intersection(rhs).count
        return 2 * Double(shared) / Double(lhs.count + rhs.count)
    }

    // MARK: - Normalisation

    private static func key(_ raw: String) -> TitleKey {
        let simplified = simplify(raw)
        let compact = simplified.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
        return TitleKey(compact: compact, bigrams: bigrams(of: compact))
    }

    /// The same pipeline without the final compaction, so a title can still be
    /// shown readably (used by the diagnostics output).
    public static func simplify(_ raw: String) -> String {
        var text = raw.precomposedStringWithCompatibilityMapping.lowercased()
        text = stripBracketed(text)
        text = stripFeatureCredit(text)
        text = stripVersionSuffix(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let bracketPairs: [(Character, Character)] = [
        ("(", ")"), ("（", "）"), ("[", "]"), ("【", "】"),
        ("〈", "〉"), ("《", "》"), ("「", "」"), ("『", "』"),
        ("〔", "〕"), ("｛", "｝")
    ]

    /// Removes `(…)`/`【…】`-style qualifiers, but never eats a whole title that
    /// *is* a bracket group.
    static func stripBracketed(_ text: String) -> String {
        var result = text
        for (open, close) in bracketPairs {
            var outside = ""
            var depth = 0
            var balanced = true
            for character in result {
                if character == open {
                    depth += 1
                    continue
                }
                if character == close {
                    if depth > 0 {
                        depth -= 1
                        continue
                    }
                    balanced = false
                }
                if depth == 0 { outside.append(character) }
            }
            guard balanced, depth == 0 else { continue }
            let hasText = outside.unicodeScalars.contains {
                CharacterSet.alphanumerics.contains($0)
            }
            if hasText { result = outside }
        }
        return result
    }

    /// Cuts a trailing feature credit: "song feat. someone" → "song".
    /// `with` is deliberately absent — it appears inside ordinary titles.
    static func stripFeatureCredit(_ text: String) -> String {
        let markers = ["featuring", "feat.", "feat", "ft.", "ft", "ｆｅａｔ．"]
        for marker in markers {
            var searchStart = text.startIndex
            while let range = text.range(of: marker, range: searchStart..<text.endIndex) {
                let startsWord = range.lowerBound == text.startIndex
                    ? false
                    : isSeparator(text[text.index(before: range.lowerBound)])
                let endsWord: Bool = {
                    guard range.upperBound < text.endIndex else { return true }
                    let next = text[range.upperBound]
                    return isSeparator(next) || next == "." || next == ")"
                }()
                if startsWord, endsWord {
                    let head = String(text[..<range.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !head.isEmpty { return head }
                }
                guard range.upperBound < text.endIndex else { break }
                searchStart = range.upperBound
            }
        }
        return text
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == " " || character == "-" || character == "–" || character == "—"
            || character == "/" || character == "," || character == "，" || character == "·"
    }

    private static let versionWords: Set<String> = [
        "single", "ep", "single version", "album version", "radio edit",
        "deluxe", "deluxe edition", "bonus track", "live", "live version",
        "remaster", "remastered", "2011 remaster", "2019 remaster"
    ]

    /// Drops a trailing " - Single" / " - EP" / " - 2011 Remaster".
    static func stripVersionSuffix(_ text: String) -> String {
        let parts = text.components(separatedBy: " - ")
        guard parts.count > 1, let last = parts.last else { return text }
        let tail = last.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikeVersion = versionWords.contains(tail)
            || tail.hasSuffix(" remaster")
            || tail.hasSuffix(" remastered")
            || (tail.contains("remaster") && tail.count < 24)
        guard looksLikeVersion else { return text }
        let head = parts.dropLast().joined(separator: " - ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return head.isEmpty ? text : head
    }

    static func bigrams(of text: String) -> Set<String> {
        let characters = Array(text)
        guard characters.count > 1 else {
            return characters.isEmpty ? [] : [String(characters[0])]
        }
        var set = Set<String>()
        set.reserveCapacity(characters.count)
        for index in 0..<(characters.count - 1) {
            set.insert(String(characters[index...index + 1]))
        }
        return set
    }
}
