import Darwin
import Foundation

public typealias SpatialBatchEvaluator = @Sendable (
    _ candidates: [SpatialCandidateInput],
    _ weights: SpatialScoreWeights,
    _ goal: SpatialLabGoal,
    _ sampleRate: Double,
    _ backend: SpatialBackend,
    _ useAppleBinaural: Bool,
    _ devSeedOffset: UInt64,
    _ progress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
) async throws -> [SpatialCandidateEvalOutcome]

private final class ChildProc: @unchecked Sendable {
    let pid: Int32
    private let lock = NSLock()
    private var reaped = false
    private var code: Int32 = -1

    init(pid: Int32) { self.pid = pid }

    var isRunning: Bool { poll() }

    private static func exitedNormally(_ st: Int32) -> Bool { (st & 0x7f) == 0 }
    private static func exitCode(_ st: Int32) -> Int32 { (st >> 8) & 0xff }
    private static func signalTerm(_ st: Int32) -> Int32 { st & 0x7f }

    @discardableResult
    func poll() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if reaped { return false }
        var st: Int32 = 0
        let r = waitpid(pid, &st, WNOHANG)
        if r == pid {
            reaped = true
            code = ChildProc.exitedNormally(st) ? ChildProc.exitCode(st) : (128 + ChildProc.signalTerm(st))
            return false
        }
        if r < 0 && errno == ECHILD {
            reaped = true
            return false
        }
        return true
    }

    var terminationStatus: Int32 {
        _ = poll()
        lock.lock()
        defer { lock.unlock() }
        return code
    }

    func killAndReapSync() {
        lock.lock()
        let already = reaped
        lock.unlock()
        if already { return }
        _ = Darwin.kill(pid, SIGKILL)
        var st: Int32 = 0
        while true {
            let r = waitpid(pid, &st, 0)
            if r == pid || (r < 0 && errno != EINTR) { break }
        }
        lock.lock()
        if !reaped {
            reaped = true
            code = ChildProc.exitedNormally(st) ? ChildProc.exitCode(st) : (128 + ChildProc.signalTerm(st))
        }
        lock.unlock()
    }
}

private final class ChildRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var children: [Int32: ChildProc] = [:]

    func register(_ c: ChildProc) {
        lock.lock()
        children[c.pid] = c
        lock.unlock()
    }

    func unregister(_ pid: Int32) {
        lock.lock()
        children.removeValue(forKey: pid)
        lock.unlock()
    }

    func killAllSync() {
        lock.lock()
        let all = Array(children.values)
        lock.unlock()
        for c in all { c.killAndReapSync() }
    }
}

private func withCStringArray<R>(_ strings: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    let ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
    defer { for p in ptrs where p != nil { free(p) } }
    var mutable = ptrs
    return mutable.withUnsafeMutableBufferPointer { buf in
        body(buf.baseAddress!)
    }
}

/// Spawns a child directly with posix_spawn into `pgid` (coordinator's group). Foundation Process
/// otherwise puts each child into its own process group on macOS, defeating kill(-pgid, SIGKILL).
private func spawnChildInGroup(executable: String, arguments: [String], stderrLogPath: String, pgid: pid_t) throws -> ChildProc {
    var attr: posix_spawnattr_t?
    guard posix_spawnattr_init(&attr) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: 12) }
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setpgroup(&attr, pgid)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))

    var fa: posix_spawn_file_actions_t?
    guard posix_spawn_file_actions_init(&fa) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: 12) }
    defer { posix_spawn_file_actions_destroy(&fa) }
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
    _ = stderrLogPath.withCString { cPath in
        posix_spawn_file_actions_addopen(&fa, 2, cPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    }

    var childPid: pid_t = 0
    let argv = [executable] + arguments
    let env = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
    let rc: Int32 = withCStringArray(argv) { argvPtr in
        withCStringArray(env) { envPtr in
            posix_spawn(&childPid, executable, &fa, &attr, argvPtr, envPtr)
        }
    }
    guard rc == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "posix_spawn 失败（代码 \(rc)）"])
    }
    return ChildProc(pid: childPid)
}

private final class ProgressStateBox: @unchecked Sendable {
    let lock = NSLock()
    var stage: String = "init"
    var stageTitle: String = "初始化评测"
    var bestScore: Double = 0
    var lastWrite: Double = 0

    func updateStage(_ s: String, _ title: String, best: Double?) {
        lock.lock()
        stage = s
        stageTitle = title
        if let best, best.isFinite { bestScore = max(bestScore, best) }
        lock.unlock()
    }

    func snapshot() -> (String, String, Double) {
        lock.lock()
        defer { lock.unlock() }
        return (stage, stageTitle, bestScore)
    }

    func noteBest(_ best: Double) {
        guard best.isFinite else { return }
        lock.lock()
        bestScore = max(bestScore, best)
        lock.unlock()
    }

    func shouldWrite(interval: Double, now: Double, force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if force || now - lastWrite >= interval {
            lastWrite = now
            return true
        }
        return false
    }
}

public enum SpatialLabCoordinator {
    private static func writeAtomic<T: Encodable>(_ value: T, to url: URL, pretty: Bool = false) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        let data = try enc.encode(value)
        try data.write(to: url, options: .atomic)
    }

    public static func failureCandidate(for input: SpatialCandidateInput, reason: String) -> SpatialEvaluatedCandidate {
        var m = SpatialMetricVector()
        m.truePeakDbTP = -120
        var checks = SpatialPresetLinter.check(input.settings)
        checks.append(SpatialStaticCheck(id: "eval-missing-result", severity: .error, title: reason, detail: "候选未返回有效评测结果，按安全门未通过处理。"))
        let scores = SpatialScoreCard.make(from: m, hasGroundTruthPA: input.settings.hasPA, staticChecks: checks)
        return SpatialEvaluatedCandidate(
            id: input.id, label: input.label, settings: input.settings, preset: input.preset,
            metrics: m, scores: scores, staticChecks: checks, dspSummary: input.settings.signalPath,
            notes: [reason]
        )
    }

    private static func normalizeOutcomes(_ outcomes: [SpatialCandidateEvalOutcome], for inputs: [SpatialCandidateInput]) -> [SpatialCandidateEvalOutcome] {
        var out: [SpatialCandidateEvalOutcome] = []
        out.reserveCapacity(inputs.count)
        for i in 0..<inputs.count {
            if i < outcomes.count {
                var o = outcomes[i]
                o.candidateID = inputs[i].id
                if o.result == nil, o.errorMessage == nil { o.errorMessage = "候选未返回结果" }
                out.append(o)
            } else {
                let reason = "候选未返回评测结果"
                out.append(SpatialCandidateEvalOutcome(candidateID: inputs[i].id, result: failureCandidate(for: inputs[i], reason: reason), errorMessage: reason))
            }
        }
        return out
    }

    private static func inProcessBatch(
        candidates: [SpatialCandidateInput],
        weights: SpatialScoreWeights,
        goal: SpatialLabGoal,
        sampleRate: Double,
        backend: SpatialBackend,
        useAppleBinaural: Bool,
        devSeedOffset: UInt64,
        isCancelled: @escaping @Sendable () -> Bool,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> [SpatialCandidateEvalOutcome] {
        var perCandidateCB: (@Sendable (Int, Int, Double) -> Void)?
        if let progress { perCandidateCB = { done, total, _ in progress(done, total) } }
        let raw = try await SpatialBinauralLab.evaluate(
            candidates, weights: weights, goal: goal, sampleRate: sampleRate, backend: backend,
            useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset,
            isCancelled: isCancelled,
            perCandidate: perCandidateCB
        )
        return normalizeOutcomes(raw, for: candidates)
    }

    private static func makeWorkerBatchEvaluator(
        workDir: URL,
        executableURL: URL,
        workerCount: Int,
        progressURL: URL?,
        progressState: ProgressStateBox,
        registry: ChildRegistry,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> SpatialBatchEvaluator {
        let batchCounter = BatchCounterBox()

        return { candidates, weights, goal, sampleRate, backend, useAppleBinaural, devSeedOffset, progressCB in
            let totalBatch = candidates.count
            guard totalBatch > 0 else { return [] }
            let state = progressState

            if !useAppleBinaural || workerCount <= 1 || totalBatch == 1 {
                return try await inProcessBatch(
                    candidates: candidates, weights: weights, goal: goal, sampleRate: sampleRate,
                    backend: backend, useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset,
                    isCancelled: isCancelled,
                    progress: { done, total in
                        progressCB(done, total)
                        let snap = state.snapshot()
                        state.noteBest(snap.2)
                        if let progressURL {
                            let p = SpatialLabProgress(stage: snap.0, stageTitle: snap.1, completed: done, total: total, currentBestScore: state.snapshot().2, message: "进程内评测 \(done)/\(total)")
                            if state.shouldWrite(interval: 0.2, now: ProcessInfo.processInfo.systemUptime, force: done == total) {
                                try? writeAtomic(p, to: progressURL)
                            }
                        }
                    }
                )
            }

            let w = max(1, min(workerCount, totalBatch))
            var slices: [[SpatialCandidateInput]] = (0..<w).map { _ in [] }
            var origIndices: [[Int]] = (0..<w).map { _ in [] }
            for (i, c) in candidates.enumerated() {
                let s = i % w
                slices[s].append(c)
                origIndices[s].append(i)
            }

            let seq = batchCounter.next()
            let batchDir = workDir.appendingPathComponent("batch-\(seq)", isDirectory: true)
            try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: false)
            defer {
                try? FileManager.default.removeItem(at: batchDir)
            }

            final class SliceRuntime {
                let index: Int
                let child: ChildProc
                let outURL: URL
                let progressFile: String
                let startUptime: Double
                var completed: Int = 0
                var best: Double = 0
                var timedOut = false
                init(index: Int, child: ChildProc, outURL: URL, progressFile: String, startUptime: Double) {
                    self.index = index
                    self.child = child
                    self.outURL = outURL
                    self.progressFile = progressFile
                    self.startUptime = startUptime
                }
            }

            var runtimes: [SliceRuntime] = []
            func killSlice(_ rt: SliceRuntime) {
                rt.child.killAndReapSync()
            }

            do {
                for s in 0..<w where !slices[s].isEmpty {
                    if isCancelled() || Task.isCancelled { throw CancellationError() }
                    let sliceJob = SpatialWorkerSliceJob(
                        candidates: slices[s], weights: weights, goal: goal, sampleRate: sampleRate,
                        backend: backend, useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset
                    )
                    let inURL = batchDir.appendingPathComponent("slice-\(s).json")
                    let outURL = batchDir.appendingPathComponent("out-\(s).json")
                    try writeAtomic(sliceJob, to: inURL)

                    let logURL = batchDir.appendingPathComponent("worker-\(s).log")
                    let child = try spawnChildInGroup(
                        executable: executableURL.path,
                        arguments: ["probe-lab-worker", inURL.path, outURL.path],
                        stderrLogPath: logURL.path,
                        pgid: getpgrp()
                    )
                    registry.register(child)
                    runtimes.append(SliceRuntime(index: s, child: child, outURL: outURL, progressFile: outURL.path + ".progress.json", startUptime: ProcessInfo.processInfo.systemUptime))
                }
            } catch {
                for rt in runtimes { killSlice(rt) }
                throw error
            }

            defer {
                for rt in runtimes where rt.child.isRunning {
                    killSlice(rt)
                }
                for rt in runtimes { registry.unregister(rt.child.pid) }
            }

            let sliceTimeout: Double = min(900, max(180, Double(totalBatch) * 90))
            let decoder = JSONDecoder()
            var slots: [SpatialCandidateEvalOutcome?] = [SpatialCandidateEvalOutcome?](repeating: nil, count: totalBatch)
            var lastReportBest: Double = 0

            while true {
                if isCancelled() || Task.isCancelled {
                    for rt in runtimes { killSlice(rt) }
                    throw CancellationError()
                }
                var allExited = true
                var completedSum = 0
                var bestInBatch = 0.0

                for rt in runtimes {
                    if !rt.child.isRunning {
                        rt.completed = max(rt.completed, slices[rt.index].count)
                    } else {
                        allExited = false
                        let elapsed = ProcessInfo.processInfo.systemUptime - rt.startUptime
                        if elapsed > sliceTimeout && !rt.timedOut {
                            rt.timedOut = true
                            killSlice(rt)
                        }
                    }
                    if !rt.timedOut, let data = try? Data(contentsOf: URL(fileURLWithPath: rt.progressFile)),
                       let sp = try? decoder.decode(SpatialLabProgress.self, from: data) {
                        rt.completed = min(slices[rt.index].count, max(rt.completed, sp.completed))
                        if let b = sp.currentBestScore, b.isFinite { rt.best = max(rt.best, b) }
                    }
                    completedSum += min(slices[rt.index].count, rt.completed)
                    bestInBatch = max(bestInBatch, rt.best)
                }

                let activeCount = runtimes.filter { $0.child.isRunning }.count
                lastReportBest = max(lastReportBest, bestInBatch)
                progressCB(min(totalBatch, completedSum), totalBatch)
                if let progressURL {
                    let snap = state.snapshot()
                    let bestScore = max(snap.2, lastReportBest)
                    state.noteBest(bestScore)
                    let msg = "并行 worker 子进程 \(activeCount)/\(runtimes.count) 运行中 · 本批 \(min(totalBatch, completedSum))/\(totalBatch)"
                    let p = SpatialLabProgress(stage: snap.0, stageTitle: snap.1, completed: min(totalBatch, completedSum), total: totalBatch, currentBestScore: bestScore, message: msg)
                    if state.shouldWrite(interval: 0.2, now: ProcessInfo.processInfo.systemUptime, force: allExited) {
                        try? writeAtomic(p, to: progressURL)
                    }
                }

                if allExited {
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            for rt in runtimes { registry.unregister(rt.child.pid) }

            // Collect valid slice outputs; mark missing slots for in-process fallback.
            for rt in runtimes {
                let s = rt.index
                let idxs = origIndices[s]
                var decodedOK = false
                if !rt.timedOut, rt.child.terminationStatus == 0, let data = try? Data(contentsOf: rt.outURL),
                   let decoded = try? JSONDecoder().decode([SpatialCandidateEvalOutcome].self, from: data),
                   decoded.count == slices[s].count {
                    decodedOK = true
                    for k in 0..<idxs.count where k < decoded.count {
                        var o = decoded[k]
                        o.candidateID = candidates[idxs[k]].id
                        if o.result == nil { decodedOK = false; break }
                        slots[idxs[k]] = o
                    }
                }
                if !decodedOK {
                    for idx in idxs { slots[idx] = nil }
                }
            }

            let missingIndices = (0..<totalBatch).filter { slots[$0] == nil }
            if !missingIndices.isEmpty {
                let missingInputs = missingIndices.map { candidates[$0] }
                var fallbackResults: [SpatialCandidateEvalOutcome] = []
                do {
                    fallbackResults = try await inProcessBatch(
                        candidates: missingInputs, weights: weights, goal: goal, sampleRate: sampleRate,
                        backend: backend, useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset,
                        isCancelled: isCancelled, progress: nil
                    )
                } catch {
                    if isCancelled() || Task.isCancelled { throw CancellationError() }
                    for inp in missingInputs {
                        if let one = try? await inProcessBatch(candidates: [inp], weights: weights, goal: goal, sampleRate: sampleRate, backend: backend, useAppleBinaural: useAppleBinaural, devSeedOffset: devSeedOffset, isCancelled: isCancelled, progress: nil).first {
                            fallbackResults.append(one)
                        } else {
                            let reason = "worker 异常且进程内补测失败"
                            fallbackResults.append(SpatialCandidateEvalOutcome(candidateID: inp.id, result: failureCandidate(for: inp, reason: reason), errorMessage: reason))
                        }
                    }
                }
                for k in 0..<missingIndices.count where k < fallbackResults.count {
                    var o = fallbackResults[k]
                    o.candidateID = candidates[missingIndices[k]].id
                    if var r = o.result {
                        r.notes.append("worker 子进程异常/超时退出，已在协调进程内补测（结果有效）。")
                        o.result = r
                    }
                    slots[missingIndices[k]] = o
                }
            }

            return (0..<totalBatch).map { i in
                slots[i] ?? SpatialCandidateEvalOutcome(candidateID: candidates[i].id, result: failureCandidate(for: candidates[i], reason: "评测结果缺失"), errorMessage: "评测结果缺失")
            }
        }
    }

    private final class BatchCounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    public static func runInProcess(job: SpatialLabJob, progress: @escaping @Sendable (SpatialLabProgress) -> Void = { _ in }) async throws -> SpatialLabReport {
        let backend: SpatialBackend = job.backend == .phase ? .hrtfHQ : job.backend
        if job.mode == .scoreOnly {
            let w = SpatialScoreWeights.preset(for: job.goal)
            let batch: SpatialBatchEvaluator = { candidates, weights, goal, rate, be, useBinaural, offset, cb in
                try await inProcessBatch(candidates: candidates, weights: weights, goal: goal, sampleRate: rate, backend: be, useAppleBinaural: useBinaural, devSeedOffset: offset, isCancelled: { Task.isCancelled }, progress: cb)
            }
            progress(SpatialLabProgress(stage: "scoreOnly", stageTitle: "预设体检评分", completed: 0, total: max(1, job.candidates.count), message: "进程内顺序评测"))
            let outcomes = try await batch(job.candidates, w, job.goal, job.sampleRate, backend, job.allowAppleBinaural, 0, { done, total in
                progress(SpatialLabProgress(stage: "scoreOnly", stageTitle: "预设体检评分", completed: done, total: total, message: "进程内评测"))
            })
            let scored = outcomes.compactMap(\.result)
            return SpatialLabReport(
                mode: .scoreOnly, goal: job.goal, osBuild: SpatialBasisProbe.currentOSBuild,
                spatialMixerAvailable: AppleCapabilities.spatialMixer, sampleRate: job.sampleRate,
                backendRaw: backend.rawValue, scoredCandidates: scored, optimization: nil,
                notes: [
                    "scoreOnly 总分显示口径：scores.weightedScore(weights: SpatialScoreWeights.preset(for: report.goal))（等价于 scores.score(for: report.goal)）。",
                    "optimize 结果总分显示口径：scores.weightedScore(weights: result.weights)。",
                ]
            )
        }

        let req = job.optimization ?? SpatialOptimizationRequest(
            goal: job.goal, sampleRate: job.sampleRate, backend: backend,
            allowAppleBinaural: job.allowAppleBinaural
        )
        progress(SpatialLabProgress(stage: "optimize", stageTitle: "参数统筹寻优", completed: 0, total: 100, message: "进程内寻优"))
        let result = try await SpatialOptimizer.run(req, progress: progress, isCancelled: { Task.isCancelled })
        return SpatialLabReport(
            mode: .optimize, goal: req.goal, osBuild: SpatialBasisProbe.currentOSBuild,
            spatialMixerAvailable: AppleCapabilities.spatialMixer, sampleRate: req.sampleRate,
            backendRaw: (req.backend == .phase ? SpatialBackend.hrtfHQ : req.backend).rawValue,
            scoredCandidates: [], optimization: result,
            notes: ["optimize 总分显示口径：scores.weightedScore(weights: report.optimization.weights)。finalists 与 baseline 均为留出集同口径结果。"]
        )
    }

    public static func runCoordinated(job: SpatialLabJob, reportURL: URL, progressURL: URL) async throws -> SpatialLabReport {
        let state = ProgressStateBox()
        try writeAtomic(SpatialLabProgress(stage: "init", stageTitle: "初始化评测", completed: 0, total: max(1, job.candidates.count), message: "协调进程启动"), to: progressURL)

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("JacketProbeLab-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let sharedRegistry = ChildRegistry()
        defer {
            sharedRegistry.killAllSync()
            try? FileManager.default.removeItem(at: workDir)
        }

        let mainBundleExec = Bundle.main.executableURL
        let exeURL: URL? = mainBundleExec ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let useWorkers: Bool = exeURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false

        let optWorkerSetting = job.optimization?.workerCount ?? 0
        let defaultWorkers = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        let workerCount = max(1, min(8, optWorkerSetting > 0 ? optWorkerSetting : defaultWorkers))

        let progressProxy: @Sendable (SpatialLabProgress) -> Void = { p in
            state.updateStage(p.stage, p.stageTitle, best: p.currentBestScore)
            state.noteBest(p.currentBestScore ?? 0)
            try? writeAtomic(p, to: progressURL)
        }

        let report: SpatialLabReport
        if !useWorkers {
            report = try await runInProcess(job: job, progress: progressProxy)
        } else if job.mode == .scoreOnly {
            let be = job.backend == .phase ? .hrtfHQ : job.backend
            let w = SpatialScoreWeights.preset(for: job.goal)
            progressProxy(SpatialLabProgress(stage: "scoreOnly", stageTitle: "预设体检评分", completed: 0, total: max(1, job.candidates.count), message: "并行 worker 离线双耳评测启动"))
            let evaluator = makeWorkerBatchEvaluator(workDir: workDir, executableURL: exeURL!, workerCount: workerCount, progressURL: progressURL, progressState: state, registry: sharedRegistry, isCancelled: { Task.isCancelled })
            let outcomes = try await evaluator(job.candidates, w, job.goal, job.sampleRate, be, job.allowAppleBinaural, 0, { done, total in
                let b = state.snapshot().2
                progressProxy(SpatialLabProgress(stage: "scoreOnly", stageTitle: "预设体检评分", completed: done, total: max(1, total), currentBestScore: b, message: "本批完成 \(done)/\(total)"))
            })
            let scored = outcomes.compactMap(\.result)
            report = SpatialLabReport(
                mode: .scoreOnly, goal: job.goal, osBuild: SpatialBasisProbe.currentOSBuild,
                spatialMixerAvailable: AppleCapabilities.spatialMixer, sampleRate: job.sampleRate,
                backendRaw: be.rawValue, scoredCandidates: scored, optimization: nil,
                notes: [
                    "scoreOnly 总分显示口径：scores.weightedScore(weights: SpatialScoreWeights.preset(for: report.goal))（等价于 scores.score(for: report.goal)）。",
                    "并行 worker 进程评测：每 worker 顺序渲染并缓存 HRTF 基与物理参考，子进程异常时协调进程自动补测。",
                    "坐标/分离项符号：dsrDb、ambientIntoPrimaryDb、primaryIntoAmbientDb、ambientToFrontLeakDb、dryToAmbientLeakDb 均为负值更优；monoLossDb 越接近 +3 dB 越接近双单声道。",
                ]
            )
        } else {
            let req = job.optimization ?? SpatialOptimizationRequest(
                goal: job.goal, sampleRate: job.sampleRate, backend: job.backend,
                allowAppleBinaural: job.allowAppleBinaural
            )
            let be: SpatialBackend = req.backend == .phase ? .hrtfHQ : req.backend
            let evaluator = makeWorkerBatchEvaluator(workDir: workDir, executableURL: exeURL!, workerCount: workerCount, progressURL: progressURL, progressState: state, registry: sharedRegistry, isCancelled: { Task.isCancelled })
            let wrappedEvaluator: SpatialBatchEvaluator = { candidates, weights, goal, rate, b, useBinaural, offset, cb in
                state.updateStage(state.snapshot().0, state.snapshot().1, best: nil)
                return try await evaluator(candidates, weights, goal, rate, b == .phase ? be : b, useBinaural, offset, cb)
            }
            let result = try await SpatialOptimizer.run(req, batchEvaluator: wrappedEvaluator, progress: progressProxy, isCancelled: { Task.isCancelled })
            report = SpatialLabReport(
                mode: .optimize, goal: req.goal, osBuild: SpatialBasisProbe.currentOSBuild,
                spatialMixerAvailable: AppleCapabilities.spatialMixer, sampleRate: req.sampleRate,
                backendRaw: be.rawValue, scoredCandidates: [], optimization: result,
                notes: [
                    "optimize 总分显示口径：scores.weightedScore(weights: report.optimization.weights)（finalists 与 baseline 均为留出集同口径结果）。",
                    "开发集候选见 devTop 与 baselineCandidates 中标注「开发集」的条目；allScored 为开发集 Stage 2 代表性候选。",
                    "坐标/分离项符号：dsrDb、ambientIntoPrimaryDb、primaryIntoAmbientDb、ambientToFrontLeakDb、dryToAmbientLeakDb 均为负值更优。",
                ]
            )
        }

        try writeAtomic(report, to: reportURL, pretty: true)
        let doneProgress = SpatialLabProgress(stage: "done", stageTitle: "完成", completed: 1, total: 1, currentBestScore: nil, message: "评测完成")
        try? writeAtomic(doneProgress, to: progressURL)
        return report
    }

    /// Entry point for `JacketAnalyzer probe-lab-worker`. Never calls `setpgid` so the worker
    /// inherits the coordinator's process group. Always exits 0 after writing output when possible.
    public static func runWorkerSlice(job: SpatialWorkerSliceJob, outputURL: URL) async throws -> [SpatialCandidateEvalOutcome] {
        let progressURL = URL(fileURLWithPath: outputURL.path + ".progress.json")
        let total = job.candidates.count
        final class ProgressBox: @unchecked Sendable {
            var best = 0.0
            var done = 0
        }
        let box = ProgressBox()
        try? writeAtomic(SpatialLabProgress(stage: "worker", stageTitle: "子进程双耳评测", completed: 0, total: max(1, total), message: "worker 已启动"), to: progressURL)

        let recordProgress: @Sendable (Int, Int, Double) -> Void = { done, tot, best in
            box.done = max(box.done, done)
            box.best = max(box.best, best)
            let p = SpatialLabProgress(stage: "worker", stageTitle: "子进程双耳评测", completed: min(total, box.done), total: max(1, tot), currentBestScore: box.best, message: "worker 已完成 \(min(total, box.done))/\(total)")
            try? writeAtomic(p, to: progressURL)
        }

        var outcomes: [SpatialCandidateEvalOutcome]
        do {
            outcomes = try await SpatialBinauralLab.evaluate(
                job.candidates, weights: job.weights, goal: job.goal, sampleRate: job.sampleRate,
                backend: job.backend, useAppleBinaural: job.useAppleBinaural, devSeedOffset: job.devSeedOffset,
                isCancelled: { false }, perCandidate: recordProgress
            )
        } catch {
            // Per-candidate isolation fallback so one failure never loses the slice.
            outcomes = []
            for c in job.candidates {
                if let r = try? await SpatialBinauralLab.evaluate(
                    [c], weights: job.weights, goal: job.goal, sampleRate: job.sampleRate,
                    backend: job.backend, useAppleBinaural: job.useAppleBinaural, devSeedOffset: job.devSeedOffset,
                    isCancelled: { false }, perCandidate: nil
                ).first {
                    outcomes.append(r)
                } else {
                    let reason = "候选评测异常：\(error.localizedDescription)"
                    outcomes.append(SpatialCandidateEvalOutcome(candidateID: c.id, result: failureCandidate(for: c, reason: reason), errorMessage: reason))
                }
                recordProgress(outcomes.count, total, box.best)
            }
        }

        let normalized = normalizeOutcomes(outcomes, for: job.candidates)
        try writeAtomic(normalized, to: outputURL)
        try? writeAtomic(SpatialLabProgress(stage: "worker", stageTitle: "子进程双耳评测", completed: total, total: max(1, total), currentBestScore: box.best, message: "worker 完成"), to: progressURL)
        return normalized
    }
}
