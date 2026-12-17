import Foundation

/// One finished (or partially finished) listening session. Play counts alone
/// cannot answer "what did I play in the last four weeks", so every track
/// change appends a compact event and the history is capped at 5000 entries.
public struct PlayEvent: Codable, Identifiable, Sendable {
    public var id: UUID
    public var trackID: UUID
    public var at: Date
    public var seconds: Double

    public init(id: UUID = UUID(), trackID: UUID, at: Date = Date(), seconds: Double = 0) {
        self.id = id
        self.trackID = trackID
        self.at = at
        self.seconds = seconds
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    @Published public private(set) var tracks: [Track] = []
    @Published public private(set) var folders: [String] = []
    /// Path fingerprints from the last scan. The 60 s refresh only decodes
    /// tags for files whose mtime or size actually changed.
    @Published public private(set) var fileSignatures: [String: FileSignature] = [:]
    @Published public private(set) var playCounts: [String: Int] = [:]
    @Published public private(set) var playEvents: [PlayEvent] = []
    @Published public private(set) var isImporting = false
    @Published public var statusMessage: String?
    @Published public var errorMessage: String?

    private let storageURL: URL
    private var rescanTimer: Timer?

    private struct Snapshot: Codable {
        var tracks: [Track]
        var folders: [String]
        var fileSignatures: [String: FileSignature]?
        var playCounts: [String: Int]?
        var playEvents: [PlayEvent]?
        /// Bumped when the metadata parser changes; a full re-read only runs
        /// once per revision instead of on every launch.
        var metadataRevision: Int?
    }

    /// Bump when the tag parser gains support for another container/key type.
    private static let currentMetadataRevision = 3
    private var metadataRevision = 0

    public init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        storageURL = base
            .appendingPathComponent("Jacket", isDirectory: true)
            .appendingPathComponent("Library.json")
        load()
        // Older snapshots may be missing album/cover/track-number tags. Re-read
        // only those files with the improved metadata parser so existing
        // libraries benefit without a manual rescan. Guarded by a revision so
        // it does not walk the whole library on every launch.
        if metadataRevision < LibraryStore.currentMetadataRevision {
            Task { await refreshIncompleteMetadata() }
        }
    }

    public func refreshIncompleteMetadata() async {
        let stale = tracks.filter(metadataNeedsRefresh).map(\.url)
        guard !stale.isEmpty else {
            if metadataRevision < LibraryStore.currentMetadataRevision {
                metadataRevision = LibraryStore.currentMetadataRevision
                persist()
            }
            return
        }
        MemoryDiagnostics.log("metadata refresh start · \(stale.count) files")
        let startedAt = Date()
        let refreshed = await Task.detached(priority: .utility) {
            LibraryScanner.scan(files: stale)
        }.value
        MemoryDiagnostics.log(String(
            format: "metadata refresh scanned · %d results · %.1fs",
            refreshed.count,
            Date().timeIntervalSince(startedAt)
        ))
        guard !refreshed.isEmpty else { return }
        var changed = false
        for var incoming in refreshed where incoming.duration > 0 {
            guard let index = tracks.firstIndex(where: { $0.path == incoming.path }) else { continue }
            let existing = tracks[index]
            guard metadataNeedsRefresh(existing) else { continue }
            incoming.id = existing.id
            incoming.isFavorite = existing.isFavorite
            incoming.dateAdded = existing.dateAdded
            tracks[index] = incoming
            changed = true
        }
        guard changed else {
            metadataRevision = LibraryStore.currentMetadataRevision
            persist()
            return
        }
        tracks.sort(by: LibraryStore.albumTrackOrder)
        metadataRevision = LibraryStore.currentMetadataRevision
        persist()
        MemoryDiagnostics.log("metadata refresh persisted")
    }

    private func metadataNeedsRefresh(_ track: Track) -> Bool {
        if track.album.isEmpty || track.album == "未知专辑" || track.trackNumber == nil {
            return true
        }
        return !ArtworkStore.hasReadableImage(for: track.artworkID)
    }

    public func importFolder(_ url: URL) async {
        guard !isImporting else { return }
        isImporting = true
        statusMessage = "正在扫描 \(url.lastPathComponent)…"
        let accessing = url.startAccessingSecurityScopedResource()
        let scanned = await Task.detached(priority: .userInitiated) {
            LibraryScanner.scan(folder: url)
        }.value
        if accessing {
            url.stopAccessingSecurityScopedResource()
        }
        if !folders.contains(url.path) {
            folders.append(url.path)
            folders.sort()
        }
        merge(scanned)
        statusMessage = scanned.isEmpty ? "未发现支持的音频文件" : "已索引 \(scanned.count) 首曲目"
        isImporting = false
        persist()
    }

    public func importFiles(_ urls: [URL]) async {
        guard !isImporting, !urls.isEmpty else { return }
        isImporting = true
        statusMessage = "正在读取音频元数据…"
        let access = urls.map { $0.startAccessingSecurityScopedResource() }
        let scanned = await Task.detached(priority: .userInitiated) {
            LibraryScanner.scan(files: urls)
        }.value
        for (index, url) in urls.enumerated() where access[index] {
            url.stopAccessingSecurityScopedResource()
        }
        merge(scanned)
        statusMessage = "已添加 \(scanned.count) 首曲目"
        isImporting = false
        persist()
    }

    /// Idempotent: call once when the UI appears. The timer fires on the main
    /// run loop and hops to a detached queue only for the actual file walk.
    public func startAutoRescan() {
        guard rescanTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.rescanFolders(silent: true)
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        rescanTimer = timer
    }

    /// Incremental refresh: stat every file under the imported folders, decode
    /// only new or rewritten ones, and drop tracks whose files disappeared.
    /// A no-op keeps the previous status message so the 60 s tick is invisible.
    public func rescanFolders(silent: Bool = false) async {
        guard !isImporting, !folders.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }
        if !silent { statusMessage = "正在更新曲库…" }

        let roots = folders.map { URL(fileURLWithPath: $0).standardizedFileURL.path + "/" }
        let outsideSignatures = fileSignatures.filter { path, _ in
            !roots.contains(where: { path.hasPrefix($0) })
        }
        let folderPaths = folders
        let current = await Task.detached(priority: .utility) { () -> [String: FileSignature] in
            var result: [String: FileSignature] = [:]
            for path in folderPaths {
                let url = URL(fileURLWithPath: path)
                let accessing = url.startAccessingSecurityScopedResource()
                for file in LibraryScanner.audioFiles(in: url) {
                    guard let signature = LibraryScanner.signature(for: file) else { continue }
                    result[file.path] = signature
                }
                if accessing { url.stopAccessingSecurityScopedResource() }
            }
            return result
        }.value

        let changed = current.filter { path, signature in
            fileSignatures[path] != signature
        }.keys
        let changedURLs = changed.map(URL.init(fileURLWithPath:))
        let vanished = tracks.filter { track in
            roots.contains(where: { track.path.hasPrefix($0) }) && current[track.path] == nil
        }
        guard !changedURLs.isEmpty || !vanished.isEmpty else {
            if !silent { statusMessage = "曲库已是最新 · \(tracks.count) 首曲目" }
            return
        }

        if !changedURLs.isEmpty {
            let scanned = await Task.detached(priority: .utility) {
                LibraryScanner.scan(files: changedURLs)
            }.value
            merge(scanned)
        }
        if !vanished.isEmpty {
            let removedIDs = Set(vanished.map(\.id.uuidString))
            tracks.removeAll { removedIDs.contains($0.id.uuidString) }
            playCounts = playCounts.filter { !removedIDs.contains($0.key) }
            playEvents.removeAll { removedIDs.contains($0.trackID.uuidString) }
        }
        fileSignatures = outsideSignatures.merging(current) { _, new in new }
        statusMessage = "曲库已更新 · \(tracks.count) 首曲目"
        persist()
    }

    public func toggleFavorite(_ track: Track) {
        guard let index = tracks.firstIndex(where: { $0.id == track.id }) else { return }
        tracks[index].isFavorite.toggle()
        persist()
    }

    public func playCount(for track: Track) -> Int {
        playCounts[track.id.uuidString] ?? 0
    }

    public func recordPlay(trackID: UUID, seconds: Double = 0) {
        let key = trackID.uuidString
        playCounts[key, default: 0] += 1
        if seconds > 0.5 {
            playEvents.append(PlayEvent(trackID: trackID, seconds: seconds))
            if playEvents.count > 5000 {
                playEvents.removeFirst(playEvents.count - 5000)
            }
        }
        persist()
    }

    /// Called when a track is paused / the app exits: attributes the elapsed
    /// seconds to the track that was actually playing, without incrementing
    /// the play count a second time.
    public func recordListening(trackID: UUID, seconds: Double) {
        guard seconds > 0.5 else { return }
        playEvents.append(PlayEvent(trackID: trackID, seconds: seconds))
        if playEvents.count > 5000 {
            playEvents.removeFirst(playEvents.count - 5000)
        }
        persist()
    }

    public func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        let removedIDs = tracks
            .filter { $0.folderPath.hasPrefix(path) }
            .map { $0.id.uuidString }
        fileSignatures = fileSignatures.filter { !$0.key.hasPrefix(path) }
        tracks.removeAll { $0.folderPath.hasPrefix(path) }
        for id in removedIDs {
            playCounts.removeValue(forKey: id)
        }
        playEvents.removeAll { removedIDs.contains($0.trackID.uuidString) }
        statusMessage = "已从 Jacket 曲库移除；原始文件未改动"
        persist()
    }

    private func merge(_ scanned: [Track]) {
        var byPath = Dictionary(uniqueKeysWithValues: tracks.map { ($0.path, $0) })
        for var incoming in scanned {
            if let existing = byPath[incoming.path] {
                incoming.id = existing.id
                incoming.isFavorite = existing.isFavorite
                incoming.dateAdded = existing.dateAdded
            }
            byPath[incoming.path] = incoming
            if let signature = LibraryScanner.signature(for: incoming.url) {
                fileSignatures[incoming.path] = signature
            }
        }
        tracks = byPath.values.sorted(by: LibraryStore.albumTrackOrder)
    }

    private nonisolated static func albumTrackOrder(_ lhs: Track, _ rhs: Track) -> Bool {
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

    private func load() {
        // Map the snapshot instead of copying it: the previous format could be
        // close to a gigabyte, and `Data(contentsOf:)` doubled that instantly.
        guard let data = try? Data(contentsOf: storageURL, options: .mappedIfSafe) else { return }
        // The legacy format embedded base64 covers and was hundreds of
        // megabytes; pretty-printed JSON also puts a space before the colon,
        // so match on size as well as on the key.
        let hadEmbeddedArtwork = data.count > 8_000_000
            || data.range(of: Data("artworkData".utf8)) != nil
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            tracks = snapshot.tracks.sorted(by: LibraryStore.albumTrackOrder)
            folders = snapshot.folders
            fileSignatures = snapshot.fileSignatures ?? [:]
            if fileSignatures.isEmpty {
                // Old snapshots have no fingerprints. Seed them by stat-ing
                // existing files; otherwise the first 60 s tick would look
                // like every file changed and trigger a full tag re-read.
                for track in tracks where !track.path.isEmpty {
                    if let signature = LibraryScanner.signature(for: track.url) {
                        fileSignatures[track.path] = signature
                    }
                }
            }
            playCounts = snapshot.playCounts ?? [:]
            playEvents = snapshot.playEvents ?? []
            metadataRevision = snapshot.metadataRevision ?? 0
            if hadEmbeddedArtwork {
                // Rewrite once in the compact format so the next launch reads a
                // few megabytes instead of a gigabyte of base64 covers.
                persist()
            }
        } catch {
            errorMessage = "无法读取已保存的曲库：\(error.localizedDescription)"
        }
    }

    private func persist() {
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            // Compact output: covers live in ArtworkStore now, so this file is
            // metadata only and no longer benefits from pretty printing.
            encoder.outputFormatting = [.sortedKeys]
            let snapshot = Snapshot(
                tracks: tracks,
                folders: folders,
                fileSignatures: fileSignatures,
                playCounts: playCounts,
                playEvents: playEvents,
                metadataRevision: metadataRevision
            )
            let data = try encoder.encode(snapshot)
            try data.write(to: storageURL, options: .atomic)
            MemoryDiagnostics.log("persist wrote \(data.count) bytes → \(storageURL.path) rev=\(metadataRevision)")
            let identifiers = Set(tracks.compactMap(\.artworkID))
            Task.detached(priority: .utility) {
                ArtworkStore.prune(keeping: identifiers)
            }
        } catch {
            errorMessage = "无法保存曲库：\(error.localizedDescription)"
            MemoryDiagnostics.log("persist failed: \(error)")
        }
    }
}
