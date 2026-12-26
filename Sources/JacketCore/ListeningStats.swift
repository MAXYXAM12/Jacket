import Foundation

/// Aggregated listening history for the home page. Everything is derived from
/// `PlayEvent`, so the statistics only describe real playback inside Jacket.
public struct ListeningStats: Sendable {
    public struct Daily: Identifiable, Sendable {
        public var id: Date { day }
        public let day: Date
        public var seconds: Double
        public var plays: Int

        public init(day: Date, seconds: Double = 0, plays: Int = 0) {
            self.day = day
            self.seconds = seconds
            self.plays = plays
        }
    }

    public struct Ranked: Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        public let title: String
        public let subtitle: String
        public let artworkID: String?
        public var seconds: Double
        public var plays: Int

        public init(
            key: String,
            title: String,
            subtitle: String,
            artworkID: String?,
            seconds: Double = 0,
            plays: Int = 0
        ) {
            self.key = key
            self.title = title
            self.subtitle = subtitle
            self.artworkID = artworkID
            self.seconds = seconds
            self.plays = plays
        }
    }

    public let recent: [Daily]
    public let totalSeconds: Double
    public let totalPlays: Int
    public let topArtists: [Ranked]
    public let topAlbums: [Ranked]
    public let topTracks: [Ranked]
    public let weekdaySeconds: [Double]
    /// Legacy play counts have no timestamp; shown separately as "历史累计".
    public let historicalSeconds: Double

    private static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1] // Mon … Sun

    public init(events: [PlayEvent], tracks: [Track], playCounts: [String: Int], windowDays: Int = 28) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let firstDay = calendar.date(byAdding: .day, value: -(windowDays - 1), to: today) ?? today
        var days: [Date: Daily] = [:]
        for offset in 0..<windowDays {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            days[day] = Daily(day: day)
        }

        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var secondsByID: [UUID: Double] = [:]
        var playsByID: [UUID: Int] = [:]
        var artist: [String: Ranked] = [:]
        var album: [String: Ranked] = [:]
        var trackRank: [UUID: Ranked] = [:]
        var weekday = [Double](repeating: 0, count: 7)
        var total = 0.0
        var playCount = 0

        for event in events where event.at >= firstDay {
            let day = calendar.startOfDay(for: event.at)
            guard days[day] != nil else { continue }
            let seconds = max(0, event.seconds)
            days[day]?.seconds += seconds
            days[day]?.plays += 1
            total += seconds
            playCount += 1
            secondsByID[event.trackID, default: 0] += seconds
            playsByID[event.trackID, default: 0] += 1
            let index = Self.weekdayOrder.firstIndex(of: calendar.component(.weekday, from: event.at)) ?? 6
            weekday[index] += seconds
        }

        var artistTrackCounts: [String: Int] = [:]
        for id in secondsByID.keys {
            if let track = tracksByID[id] { artistTrackCounts[track.displayAlbumArtist, default: 0] += 1 }
        }
        for (id, seconds) in secondsByID {
            guard let item = tracksByID[id] else { continue }
            let plays = playsByID[id] ?? 0
            trackRank[id] = Ranked(
                key: id.uuidString,
                title: item.title,
                subtitle: item.artist,
                artworkID: item.artworkID,
                seconds: seconds,
                plays: plays
            )
            let artistKey = item.displayAlbumArtist
            if artist[artistKey] == nil {
                artist[artistKey] = Ranked(
                    key: artistKey,
                    title: artistKey,
                    subtitle: "\(artistTrackCounts[artistKey, default: 0]) 首曲目",
                    artworkID: item.artworkID
                )
            }
            artist[artistKey]?.seconds += seconds
            artist[artistKey]?.plays += plays
            let albumKey = item.albumGroupingKey
            if album[albumKey] == nil {
                album[albumKey] = Ranked(
                    key: albumKey,
                    title: item.album,
                    subtitle: item.displayAlbumArtist,
                    artworkID: item.artworkID
                )
            }
            album[albumKey]?.seconds += seconds
            album[albumKey]?.plays += plays
        }

        // Historically the app only stored a per-track counter; keep it visible
        // instead of pretending those plays happened in the last four weeks.
        var historical = 0.0
        for track in tracks {
            let count = playCounts[track.id.uuidString] ?? 0
            let seconds = Double(count) * track.duration
            historical += seconds
            // Old snapshots have counters but no timestamps. If there are no
            // dated events yet, use those counters for the "most played"
            // panels instead of showing empty cards.
            guard total == 0, count > 0 else { continue }
            trackRank[track.id] = Ranked(
                key: track.id.uuidString,
                title: track.title,
                subtitle: track.artist,
                artworkID: track.artworkID,
                seconds: seconds,
                plays: count
            )
            let artistKey = track.displayAlbumArtist
            if artist[artistKey] == nil {
                artist[artistKey] = Ranked(
                    key: artistKey, title: artistKey, subtitle: "历史累计", artworkID: track.artworkID
                )
            }
            artist[artistKey]?.seconds += seconds
            artist[artistKey]?.plays += count
            let albumKey = track.albumGroupingKey
            if album[albumKey] == nil {
                album[albumKey] = Ranked(
                    key: albumKey, title: track.album, subtitle: track.displayAlbumArtist, artworkID: track.artworkID
                )
            }
            album[albumKey]?.seconds += seconds
            album[albumKey]?.plays += count
        }

        self.recent = days.values.sorted { $0.day < $1.day }
        self.totalSeconds = total
        self.totalPlays = playCount
        self.topArtists = artist.values.sorted { $0.seconds > $1.seconds }.prefix(5).map { $0 }
        self.topAlbums = album.values.sorted { $0.seconds > $1.seconds }.prefix(5).map { $0 }
        self.topTracks = trackRank.values.sorted { $0.seconds > $1.seconds }.prefix(5).map { $0 }
        self.weekdaySeconds = weekday
        self.historicalSeconds = historical
    }

    public var hasHistory: Bool { totalSeconds > 0 }
}
