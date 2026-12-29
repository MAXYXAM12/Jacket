import Foundation

public enum SpatialCorpusRunner {
    public enum RunnerError: LocalizedError {
        case missingBinary
        case nonZeroExit(Int32, String)
        case timedOut(String)

        public var errorDescription: String? {
            switch self {
            case .missingBinary: return "找不到同目录下的 JacketAnalyzer 子进程程序。"
            case .nonZeroExit(let code, let tail): return "曲库评测子进程异常退出（状态码 \(code)）：\(tail)"
            case .timedOut(let what): return "曲库评测超时：\(what)"
            }
        }
    }

    private static func analyzerURL() throws -> URL {
        let fm = FileManager.default
        if let exe = Bundle.main.executableURL {
            let sibling = exe.deletingLastPathComponent().appendingPathComponent("JacketAnalyzer")
            if fm.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        let dev = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent(".build/out/Products/Release/JacketAnalyzer")
        if fm.isExecutableFile(atPath: dev.path) { return dev }
        throw RunnerError.missingBinary
    }

    public static func defaultMusicRoots() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent("Music").path, home.appendingPathComponent("Desktop/Music").path]
        return candidates.filter { FileManager.default.fileExists(atPath: $0) }
    }

    private static func terminate(_ p: Process) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        p.terminate()
        usleep(40_000)
        if p.isRunning { _ = Darwin.kill(pid, SIGKILL) }
    }

    private static func logTail(_ url: URL, maxChars: Int = 1200) -> String {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        if s.count <= maxChars { return s }
        return String(s.suffix(maxChars))
    }

    private static func runProcess(_ binary: URL, args: [String], logURL: URL, timeout: Double) async throws {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: logURL)
        defer { try? fh.close() }
        let p = Process()
        p.executableURL = binary
        p.arguments = args
        p.standardOutput = fh
        p.standardError = fh
        try p.run()
        let start = ProcessInfo.processInfo.systemUptime
        do {
            while p.isRunning {
                if Task.isCancelled {
                    terminate(p)
                    throw CancellationError()
                }
                if ProcessInfo.processInfo.systemUptime - start > timeout {
                    terminate(p)
                    throw RunnerError.timedOut(args.first ?? "corpus")
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        } catch {
            terminate(p)
            throw error
        }
        guard p.terminationStatus == 0 else {
            throw RunnerError.nonZeroExit(p.terminationStatus, logTail(logURL))
        }
    }

    public static func runPrepare(request: SpatialCorpusPrepareRequest, manifestURL: URL, timeout: Double = 1200) async throws -> SpatialCorpusManifest {
        let binary = try analyzerURL()
        let fm = FileManager.default
        let workDir = manifestURL.deletingLastPathComponent().appendingPathComponent("prepare-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }
        let jobURL = workDir.appendingPathComponent("prepare-job.json")
        let logURL = workDir.appendingPathComponent("prepare.log")
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(request).write(to: jobURL, options: .atomic)
        try await runProcess(binary, args: ["corpus-prepare", jobURL.path, manifestURL.path], logURL: logURL, timeout: timeout)
        return try JSONDecoder().decode(SpatialCorpusManifest.self, from: Data(contentsOf: manifestURL))
    }

    public static func runBench(job: SpatialCorpusJob, parallelWorkers: Int = 4, timeoutPerShard: Double = 3600, progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> [SpatialSceneEvalRecord] {
        let binary = try analyzerURL()
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("JacketCorpusBench-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: workDir) }

        let shards = max(1, min(job.shardCount, max(1, job.suite.sceneCount)))
        let totalRecords = job.suite.sceneCount * max(1, job.candidates.count)
        struct ShardJob {
            let index: Int
            let jobURL: URL
            let outURL: URL
            let logURL: URL
            var startedAt: Double?
            var done: Bool = false
            var reportedDone: Int = 0
        }
        var shardsArr: [ShardJob] = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        for i in 0..<shards {
            var j = job
            j.shardIndex = i
            j.shardCount = shards
            let ju = workDir.appendingPathComponent("job-\(i).json")
            try enc.encode(j).write(to: ju, options: .atomic)
            shardsArr.append(ShardJob(index: i, jobURL: ju,
                                      outURL: workDir.appendingPathComponent("out-\(i).json"),
                                      logURL: workDir.appendingPathComponent("log-\(i).log")))
        }

        var procs: [Int: Process] = [:]
        var openHandles: [ObjectIdentifier: FileHandle] = [:]
        func closeHandle(_ p: Process) {
            if let h = openHandles.removeValue(forKey: ObjectIdentifier(p)) { try? h.close() }
        }
        func killAllRunning() {
            for (_, p) in procs { terminate(p); closeHandle(p) }
            procs.removeAll()
        }
        defer {
            for h in openHandles.values { try? h.close() }
        }

        let workers = max(1, parallelWorkers)
        let sceneCount = job.suite.sceneCount
        let candCount = max(1, job.candidates.count)
        func assignedCount(_ shardIdx: Int) -> Int {
            guard shardIdx < sceneCount else { return 0 }
            return ((sceneCount - 1 - shardIdx) / shards + 1) * candCount
        }
        var lastReport = 0.0
        do {
            while true {
                if Task.isCancelled {
                    killAllRunning()
                    throw CancellationError()
                }
                for idx in shardsArr.indices where shardsArr[idx].startedAt == nil && !shardsArr[idx].done {
                    if procs.count >= workers { break }
                    FileManager.default.createFile(atPath: shardsArr[idx].logURL.path, contents: nil)
                    guard let fh = try? FileHandle(forWritingTo: shardsArr[idx].logURL) else { throw RunnerError.missingBinary }
                    let p = Process()
                    p.executableURL = binary
                    p.arguments = ["corpus-bench", shardsArr[idx].jobURL.path, shardsArr[idx].outURL.path, String(shardsArr[idx].index), String(shards)]
                    p.standardOutput = fh
                    p.standardError = fh
                    do { try p.run() } catch { try? fh.close(); throw error }
                    openHandles[ObjectIdentifier(p)] = fh
                    shardsArr[idx].startedAt = ProcessInfo.processInfo.systemUptime
                    procs[idx] = p
                }

                for (idx, p) in Array(procs) {
                    let shardPos = shardsArr.firstIndex { $0.index == idx }!
                    if !p.isRunning {
                        closeHandle(p)
                        procs.removeValue(forKey: idx)
                        if p.terminationStatus != 0 {
                            let tail = logTail(shardsArr[shardPos].logURL)
                            killAllRunning()
                            throw RunnerError.nonZeroExit(p.terminationStatus, tail)
                        }
                        shardsArr[shardPos].done = true
                    } else if let st = shardsArr[shardPos].startedAt, ProcessInfo.processInfo.systemUptime - st > timeoutPerShard {
                        let tail = logTail(shardsArr[shardPos].logURL)
                        killAllRunning()
                        throw RunnerError.timedOut("分片 \(idx)：\(tail)")
                    }
                }

                var completedRecs = 0
                for s in shardsArr {
                    if s.done { completedRecs += assignedCount(s.index) }
                    else if s.startedAt != nil, let txt = try? String(contentsOf: s.logURL, encoding: .utf8) {
                        var lastA = 0
                        for line in txt.split(separator: "\n") where line.hasPrefix("PROGRESS ") {
                            let parts = line.split(separator: " ")
                            if parts.count >= 4 {
                                let ab = parts[3].split(separator: "/")
                                if ab.count == 2, let a = Int(ab[0]) { lastA = a }
                            }
                        }
                        completedRecs += min(lastA * candCount, assignedCount(s.index))
                    }
                }
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastReport > 0.4 {
                    lastReport = now
                    let frac = totalRecords > 0 ? min(1.0, Double(completedRecs) / Double(totalRecords)) : 0
                    progress(frac, "已完成约 \(completedRecs)/\(totalRecords) 项全链路评测（并行子进程 \(procs.count)）")
                }

                if procs.isEmpty && !shardsArr.contains(where: { $0.startedAt == nil }) { break }
                try await Task.sleep(nanoseconds: 350_000_000)
            }
        } catch {
            killAllRunning()
            throw error
        }

        var all: [SpatialSceneEvalRecord] = []
        let dec = JSONDecoder()
        for s in shardsArr {
            let data = try Data(contentsOf: s.outURL)
            all += try dec.decode([SpatialSceneEvalRecord].self, from: data)
        }
        all.sort { ($0.sceneIndex, $0.candidateID) < ($1.sceneIndex, $1.candidateID) }
        progress(1.0, "完成 \(all.count) 项全链路渲染评测")
        return all
    }

}
