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
    private let usesSynchronousStorage: Bool
    private let writeQueue = DispatchQueue(label: "jacket.library.persistence", qos: .utility)
    private var pendingWrite: Task<Void, Never>?
    private struct MissingTrack: Codable, Sendable {
        var track: Track
        var signature: FileSignature?
    }
    private var missingTracks: [MissingTrack] = []
    private var loadFailed = false
    @Published public private(set) var individualFiles: Set<String> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    @Published public private(set) var incompleteFolders: Set<String> = []

    private var rescanTimer: Timer?

    private struct Snapshot: Codable, Sendable {
        var tracks: [Track]
        var folders: [String]
        var individualFiles: [String]?
        var fileSignatures: [String: FileSignature]?
        var playCounts: [String: Int]?
        var playEvents: [PlayEvent]?
        /// Bumped when the metadata parser changes; a full re-read only runs
        /// once per revision instead of on every launch.
        var metadataRevision: Int?
        var missingTracks: [MissingTrack]?
    }

    /// Bump when the tag parser gains support for another container/key type.
    private static let currentMetadataRevision = 3
    private var metadataRevision = 0

    public init(storageURL customURL: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        usesSynchronousStorage = customURL != nil
        storageURL = customURL ?? base
            .appendingPathComponent(JacketAppVariant.applicationSupportName, isDirectory: true)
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
        await acquireScan()
        defer { releaseScan() }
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

    public static nonisolated func contains(_ path: String, in root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    // Imports from downloads, the Finder and the picker may arrive during a timer scan.
    private func acquireScan() async {
        if isImporting {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isImporting = true
        }
    }

    private func releaseScan() {
        if waiting.isEmpty { isImporting = false }
        else { waiting.removeFirst().resume() }
    }

    public func importFolder(_ url: URL) async { await importFiles([url]) }

    public func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        await acquireScan()
        defer { releaseScan() }
        statusMessage = "正在扫描 \(urls.count) 个来源…"
        await update(urls, refreshing: false, silent: false)
    }

    private struct Batch: Sendable {
        var roots = Set<String>()
        var incomplete = Set<String>()
        var singles = Set<String>()
        var confirmedMissingSingles = Set<String>()
        var signatures: [String: FileSignature] = [:]
        var decoded: [Track] = []
        var skipped = 0
        var unreadable = Set<String>()
    }

    private nonisolated static func scan(_ urls: [URL], known: [String: FileSignature], refreshingRoots: Set<String>, refreshingSingles: Set<String>) -> Batch {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        var batch = Batch()
        for original in urls {
            guard original.isFileURL else { batch.skipped += 1; continue }
            let url = original.standardizedFileURL
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if refreshingRoots.contains(url.path) || values?.isDirectory == true {
                guard batch.roots.insert(url.path).inserted else { continue }
                let walk = LibraryScanner.inventory(in: url)
                if !walk.complete { batch.incomplete.insert(url.path) }
                for file in walk.files {
                    if let signature = LibraryScanner.signature(for: file) {
                        batch.signatures[file.standardizedFileURL.path] = signature
                    } else { batch.incomplete.insert(url.path) }
                }
            } else if values?.isRegularFile == true,
                      LibraryScanner.supportedExtensions.contains(url.pathExtension.lowercased()),
                      let signature = LibraryScanner.signature(for: url) {
                batch.singles.insert(url.path)
                batch.signatures[url.path] = signature
            } else if refreshingSingles.contains(url.path),
                      LibraryPresence.confirmedMissingStandalone(url) {
                batch.confirmedMissingSingles.insert(url.path)
            } else { batch.skipped += 1 }
        }
        let changed = batch.signatures.compactMap { path, signature in
            known[path] == signature ? nil : URL(fileURLWithPath: path)
        }
        for track in LibraryScanner.scan(files: changed) {
            if track.sampleRate > 0 && track.duration > 0 {
                batch.decoded.append(track)
            } else {
                // Retry an unfinished download next time. Never let a failed
                // parse wipe out an existing track's metadata or history.
                batch.skipped += 1
                batch.signatures.removeValue(forKey: track.path)
                batch.unreadable.insert(track.path)
                batch.singles.remove(track.path)
            }
        }
        return batch
    }

    private func update(_ urls: [URL], refreshing: Bool, silent: Bool) async {
        let known = fileSignatures
        let refreshingRoots = refreshing ? Set(folders) : []
        let refreshingSingles = refreshing ? individualFiles : []
        let batch = await Task.detached(priority: silent ? .utility : .userInitiated) {
            Self.scan(urls, known: known, refreshingRoots: refreshingRoots, refreshingSingles: refreshingSingles)
        }.value
        let previous = Set(folders)
        let previousSingles = individualFiles
        if !batch.singles.isEmpty { individualFiles.formUnion(batch.singles) }
        let roots = previous.union(batch.roots)
        if previous != roots { folders = roots.sorted() }
        let previousMissing = incompleteFolders
        let missing = incompleteFolders.subtracting(batch.roots).union(batch.incomplete)
        if missing != incompleteFolders { incompleteFolders = missing }

        let vanished = refreshing ? tracks.filter { item in
            guard batch.signatures[item.path] == nil, !batch.unreadable.contains(item.path) else { return false }
            if individualFiles.contains(item.path) {
                return batch.confirmedMissingSingles.contains(item.path)
            }
            return batch.roots.contains { Self.contains(item.path, in: $0) }
                && !batch.incomplete.contains { Self.contains(item.path, in: $0) }
        } : []
        let added = batch.decoded.filter { known[$0.path] == nil }.count
        let updated = batch.decoded.count - added
        let unchanged = batch.signatures.count - batch.decoded.count
        let changes = !batch.decoded.isEmpty || !vanished.isEmpty || previous != roots || previousSingles != individualFiles
        if changes {
            // Archive disappeared entries before reconciling, so a rename can retain identity.
            archive(vanished)
            merge(batch.decoded, signatures: batch.signatures)
            fileSignatures.merge(batch.signatures) { _, new in new }
            persist()
        }
        if !silent || changes || previousMissing != missing {
            var parts = ["新增 \(added)", "更新 \(updated)", "未变 \(unchanged)"]
            let archivedIDs = Set(missingTracks.map { $0.track.id })
            let archivedCount = vanished.filter { archivedIDs.contains($0.id) }.count
            if archivedCount > 0 { parts.append("离线索引 \(archivedCount)（保留历史）") }
            if batch.skipped > 0 { parts.append("跳过 \(batch.skipped)") }
            if !batch.incomplete.isEmpty { parts.insert("\(batch.incomplete.count) 个目录未完整读取，保留索引", at: 0) }
            statusMessage = parts.joined(separator: " · ")
        }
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
        guard (!silent || !isImporting), !folders.isEmpty || !individualFiles.isEmpty else { return }
        await acquireScan()
        defer { releaseScan() }
        if !silent { statusMessage = "正在更新曲库…" }
        await update((folders + individualFiles.sorted()).map { URL(fileURLWithPath: $0) }, refreshing: true, silent: silent)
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

    /// Upsert one event per actual transport session (pause/resume and settings
    /// reloads retain the session ID). Repeated tracks get new session IDs.
    public func recordSession(_ event: PlayEvent) {
        guard event.seconds.isFinite, event.seconds >= 0,
              tracks.contains(where: { $0.id == event.trackID }) else { return }
        if let index = playEvents.firstIndex(where: { $0.id == event.id }) {
            guard event.seconds > playEvents[index].seconds else { return }
            playEvents[index].seconds = event.seconds
        } else {
            playCounts[event.trackID.uuidString, default: 0] += 1
            playEvents.append(event)
            if playEvents.count > 5000 { playEvents.removeFirst(playEvents.count - 5000) }
        }
        persist()
    }

    public func removeSingle(_ path: String) {
        guard !isImporting, individualFiles.remove(path) != nil else { return }
        if folders.contains(where: { Self.contains(path, in: $0) }) {
            statusMessage = "已取消单独索引，所在文件夹仍自动更新该曲目"
        } else {
            forget(tracks.filter { $0.path == path })
            statusMessage = "已从曲库移除单曲 · 原文件未改动"
        }
        let retired = missingTracks.filter { $0.track.path == path && !folders.contains { Self.contains(path, in: $0) } }
        deleteArchived(retired)
        persist()
    }

    public func removeFolder(_ path: String) {
        guard !isImporting, folders.contains(path) else { return }
        folders.removeAll { $0 == path }
        incompleteFolders.remove(path)
        let removed = tracks.filter { item in
            Self.contains(item.path, in: path) && !individualFiles.contains(item.path)
                && !folders.contains { Self.contains(item.path, in: $0) }
        }
        forget(removed)
        deleteArchived(missingTracks.filter { entry in
            Self.contains(entry.track.path, in: path) && !individualFiles.contains(entry.track.path)
                && !folders.contains { Self.contains(entry.track.path, in: $0) }
        })
        statusMessage = "已移除来源，减少 \(removed.count) 首 · 原文件未改动"
        persist()
    }

    private func forget(_ removed: [Track]) {
        guard !removed.isEmpty else { return }
        let ids = Set(removed.map(\.id))
        let paths = Set(removed.map(\.path))
        tracks.removeAll { ids.contains($0.id) }
        fileSignatures = fileSignatures.filter { !paths.contains($0.key) }
        let keys = Set(ids.map(\.uuidString))
        playCounts = playCounts.filter { !keys.contains($0.key) }
        playEvents.removeAll { ids.contains($0.trackID) }
    }

    private func archive(_ removed: [Track]) {
        guard !removed.isEmpty else { return }
        let paths = Set(removed.map(\.path))
        missingTracks.append(contentsOf: removed.map { MissingTrack(track: $0, signature: fileSignatures[$0.path]) })
        tracks.removeAll { paths.contains($0.path) }
        fileSignatures = fileSignatures.filter { !paths.contains($0.key) }
    }

    private func deleteArchived(_ entries: [MissingTrack]) {
        let ids = Set(entries.map { $0.track.id })
        missingTracks.removeAll { ids.contains($0.track.id) }
        for id in ids { playCounts.removeValue(forKey: id.uuidString) }
        playEvents.removeAll { ids.contains($0.trackID) }
    }

    private func merge(_ scanned: [Track], signatures: [String: FileSignature]) {
        var byPath = Dictionary(uniqueKeysWithValues: tracks.map { ($0.path, $0) })
        let archived = Dictionary(grouping: missingTracks.compactMap { entry -> (String, MissingTrack)? in
            entry.signature?.identity.map { ($0, entry) }
        }, by: { $0.0 })
        let incomingIdentities = Dictionary(grouping: scanned.compactMap { item in
            signatures[item.path]?.identity
        }, by: { $0 })
        var restored = Set<UUID>()
        for var incoming in scanned {
            let identity = signatures[incoming.path]?.identity
            var existing = byPath[incoming.path]
            if existing == nil, let identity, incomingIdentities[identity]?.count == 1,
               let candidates = archived[identity], candidates.count == 1,
               let old = candidates.first?.1, !restored.contains(old.track.id),
               old.signature?.size == signatures[incoming.path]?.size,
               old.signature?.modified == signatures[incoming.path]?.modified {
                existing = old.track
                restored.insert(old.track.id)
                if individualFiles.remove(old.track.path) != nil {
                    individualFiles.insert(incoming.path)
                }
            }
            if let existing {
                incoming.id = existing.id
                incoming.isFavorite = existing.isFavorite
                incoming.dateAdded = existing.dateAdded
            }
            byPath[incoming.path] = incoming
        }
        missingTracks.removeAll { restored.contains($0.track.id) }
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
        guard let data = try? Data(contentsOf: storageURL, options: .mappedIfSafe) else {
            if FileManager.default.fileExists(atPath: storageURL.path) {
                loadFailed = true
                errorMessage = "无法读取已保存的曲库，已禁止覆盖原文件。"
            }
            return
        }
        // The legacy format embedded base64 covers and was hundreds of
        // megabytes; pretty-printed JSON also puts a space before the colon,
        // so match on size as well as on the key.
        let hadEmbeddedArtwork = data.count > 8_000_000
            || data.range(of: Data("artworkData".utf8)) != nil
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            tracks = snapshot.tracks.sorted(by: LibraryStore.albumTrackOrder)
            folders = snapshot.folders
            individualFiles = Set(snapshot.individualFiles ?? tracks.map(\.path).filter { path in
                !folders.contains { Self.contains(path, in: $0) }
            })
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
            // Populate identity lazily for existing snapshots before the first rescan.
            for track in tracks where fileSignatures[track.path]?.identity == nil {
                if let fresh = LibraryScanner.signature(for: track.url),
                   let old = fileSignatures[track.path], fresh.modified == old.modified && fresh.size == old.size {
                    fileSignatures[track.path] = fresh
                }
            }
            missingTracks = snapshot.missingTracks ?? []
            playCounts = snapshot.playCounts ?? [:]
            playEvents = snapshot.playEvents ?? []
            metadataRevision = snapshot.metadataRevision ?? 0
            if hadEmbeddedArtwork {
                // Rewrite once in the compact format so the next launch reads a
                // few megabytes instead of a gigabyte of base64 covers.
                persist()
            }
        } catch {
            loadFailed = true
            errorMessage = "无法读取已保存的曲库：\(error.localizedDescription)"
        }
    }

    private func snapshotForWrite() -> Snapshot {
        Snapshot(tracks: tracks, folders: folders, individualFiles: individualFiles.sorted(),
                 fileSignatures: fileSignatures, playCounts: playCounts,
                 playEvents: playEvents, metadataRevision: metadataRevision, missingTracks: missingTracks)
    }

    private nonisolated static func write(_ snapshot: Snapshot, to url: URL) -> String? {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(snapshot).write(to: url, options: .atomic)
            return nil
        } catch { return error.localizedDescription }
    }

    private func persist() {
        guard !loadFailed else { return } // Never overwrite an unreadable existing library.
        if usesSynchronousStorage { flushPersistence(); return }
        pendingWrite?.cancel()
        // Coalesce edits; copy-on-write snapshots are serialized off the UI actor.
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.snapshotForWrite()
            let url = self.storageURL
            let queue = self.writeQueue
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                queue.async {
                    let error = Self.write(snapshot, to: url)
                    if let error {
                        Task { @MainActor [weak self] in self?.errorMessage = "无法保存曲库：\(error)" }
                    }
                    done.resume()
                }
            }
        }
    }

    /// Drain pending snapshots at termination. Test stores also use this path.
    public func flushPersistence() {
        pendingWrite?.cancel()
        guard !loadFailed else { return }
        let snapshot = snapshotForWrite()
        let url = storageURL
        if let error = writeQueue.sync(execute: { Self.write(snapshot, to: url) }) {
            errorMessage = "无法保存曲库：\(error)"
        }
    }
}
