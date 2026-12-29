import Foundation

public enum SpatialBenchSelfTest {
    public enum Failure: LocalizedError {
        case check(String)
        public var errorDescription: String? {
            switch self {
            case .check(let m): return m
            }
        }
    }

    public static func run(outputURL: URL) async throws {
        let t0 = ProcessInfo.processInfo.systemUptime
        var checks: [String] = []
        var passed = false
        var binauralRan = false

        func writeSummary() {
            var root: [String: Any] = [
                "passed": passed,
                "spatialMixer": AppleCapabilities.spatialMixer,
                "binauralRan": binauralRan,
                "checks": checks,
                "elapsedSeconds": ProcessInfo.processInfo.systemUptime - t0,
            ]
            if ProcessInfo.processInfo.environment["JACKET_PROBE_LAB_E2E_APPLEWORKER"] == "1" {
                root["appleWorkerE2E"] = checks.contains { $0.hasPrefix("AppleWorker E2E OK") }
            }
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: outputURL, options: .atomic)
            }
        }

        do {
            // 1. Pure CPU numeric & P/A checks on background executor.
            let cpuLogs = try await Task.detached(priority: .userInitiated) {
                try SpatialBenchmark.runNumericSelfChecks(paSeconds: 1.0, sampleRate: 48_000)
            }.value
            checks.append(contentsOf: cpuLogs)

            // 2. NNLS solver and centroid recovery on synthetic basis dictionary.
            try runNNLSChecks()
            checks.append("NNLS 非负权重恢复与质心方位合成测试 OK")
            print("PASS NNLS recovery & synthetic basis centroid")

            // 3. Quick hierarchy, catalog and search smoke.
            let stages = SpatialDspHierarchy.inspect(settings: SpatialSettings.adaptiveReference)
            try requireCheck(stages.map(\.code) == (0...10).map { "L\($0)" }, "Hierarchy stages must be L0...L10 in order")
            let keys = SpatialDspHierarchy.parameterCatalog.map(\.key)
            try requireCheck(Set(keys).count == keys.count, "Catalog keys must be unique")
            try requireCheck(!SettingsSearchEngine.search("HRTF").isEmpty && SettingsSearchEngine.search("寻优").isEmpty == false, "Search should find HRTF and 寻优")
            checks.append("Hierarchy L0–L10 顺序、参数目录唯一性与搜索 smoke OK")

            for line in cpuLogs { print("PASS", line) }

            // 4. Binaural smoke on real Apple Spatial Mixer.
            if AppleCapabilities.spatialMixer {
                binauralRan = true
                let smokeLogs = try await runBinauralSmoke()
                checks.append(contentsOf: smokeLogs)
                for l in smokeLogs { print("PASS", l) }
            } else {
                print("SKIP Spatial Mixer binaural smoke (component unavailable)")
            }

            // 5. Optional end-to-end AppleWorker.runSpatialLab + cancellation verification.
            if ProcessInfo.processInfo.environment["JACKET_PROBE_LAB_E2E_APPLEWORKER"] == "1" {
                let e2eLog = try await runAppleWorkerE2E()
                checks.append(e2eLog)
                print("PASS", e2eLog)
            }
            if ProcessInfo.processInfo.environment["JACKET_PROBE_LAB_E2E_CANCEL"] == "1" {
                let cancelLog = try await runAppleWorkerCancellation()
                checks.append(cancelLog)
                print("PASS", cancelLog)
            }

            passed = true
            writeSummary()
            print(String(format: "PASS probe-lab-selftest 全部通过（binauralRan=%d, spatialMixer=%d），耗时 %.2f s", binauralRan, AppleCapabilities.spatialMixer, ProcessInfo.processInfo.systemUptime - t0))
        } catch {
            checks.append("FAIL: \((error as? LocalizedError)?.errorDescription ?? String(describing: error))")
            writeSummary()
            print("FAIL probe-lab-selftest:", (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            throw error
        }
    }

    private static func requireCheck(_ cond: Bool, _ msg: String) throws {
        if !cond { throw Failure.check(msg) }
    }

    private static func runNNLSChecks() throws {
        let az: [Double] = [-60, -40, -20, 0, 20, 40, 60, 90]
        let n = 256
        var rngState: UInt64 = 0x7777_1111_2222_3333
        func nextU() -> Double {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            return Double((rngState >> 11) & ((1 << 53) - 1)) / 9_007_199_254_740_992.0 - 0.5
        }
        var basis = [[Double]]()
        for k in 0..<az.count {
            var col = [Double](repeating: 0, count: n)
            for i in 0..<n {
                // Structured direction-like basis: correlated spatial kernel per azimuth + small unique part.
                let env = exp(-Double(i) / 18.0)
                col[i] = env * (sin(Double(i) * 0.07 * Double(k + 1)) * 0.25 + (i == k * 7 + 10 ? 4.0 : 0)) + nextU() * 0.08
            }
            basis.append(col)
        }
        var gram = [[Double]](repeating: [Double](repeating: 0, count: az.count), count: az.count)
        for i in 0..<az.count {
            for j in 0..<az.count {
                var s = 0.0
                for t in 0..<n { s += basis[i][t] * basis[j][t] }
                gram[i][j] = s
            }
        }
        var wTrue = [Double](repeating: 0, count: az.count)
        wTrue[1] = 2.5  // -40 deg
        wTrue[3] = 1.0  // 0 deg
        wTrue[5] = 1.5  // +40 deg
        var y = [Double](repeating: 0, count: n)
        for k in 0..<az.count where wTrue[k] > 0 {
            for t in 0..<n { y[t] += wTrue[k] * basis[k][t] }
        }
        var b = [Double](repeating: 0, count: az.count)
        for k in 0..<az.count {
            var s = 0.0
            for t in 0..<n { s += basis[k][t] * y[t] }
            b[k] = s
        }
        let w = SpatialBinauralLab.solveNNLS(gram: gram, vector: b, sweeps: 400)
        try requireCheck(w.allSatisfy { $0 >= 0 }, "NNLS weights must be non-negative")
        var maxRelErr = 0.0
        for k in 0..<az.count { maxRelErr = max(maxRelErr, abs(w[k] - wTrue[k]) / max(1, wTrue[k])) }
        try requireCheck(maxRelErr < 1e-3, "NNLS weight recovery error too large: \(maxRelErr)")
        let cTrue = (wTrue[1] * az[1] + wTrue[3] * az[3] + wTrue[5] * az[5]) / (wTrue[1] + wTrue[3] + wTrue[5])
        let cEst = SpatialBinauralLab.centroidAzimuth(weights: w, azimuths: az)
        try requireCheck(abs(cEst.centroid - cTrue) < 0.05, "NNLS centroid mismatch: \(cEst.centroid) vs \(cTrue)")
        print(String(format: "NNLS synthetic centroid %.4f° vs true %.4f°, max weight rel err %.2e", cEst.centroid, cTrue, maxRelErr))
    }

    @MainActor
    private static func runBinauralSmoke() async throws -> [String] {
        let rate = 48_000.0
        var dryDirect = SpatialSettings.modeDefaults(.directStereo)
        dryDirect.enabled = true
        dryDirect.sideAzimuthDeg = 30
        dryDirect.next.backend = .hrtfHQ
        dryDirect.roomEnabledAcrossLayouts = false
        dryDirect.normalize()

        let refAdaptive = SpatialSettings.adaptiveReference

        var ext = SpatialSettings.adaptiveReference
        ext.next.backend = .hrtfHQ
        ext.selectPAModel(SpatialModelVersion.legacy)
        ext.next.ambient = .multiband
        ext.next.diffusionAmount = 0.85
        ext.next.ambientAngle = 125
        ext.setEffectiveAmbientSideSend(0.72)
        ext.setEffectiveAmbientMidSend(0.48)
        ext.roomEnabledAcrossLayouts = true
        ext.next.room = .jacket
        ext.erPreset = .mediumRoom
        ext.sideReverbBlend = 0.35
        ext.earlyLevelDb = -18
        ext.lateLevelDb = -20
        ext.lateRt60Seconds = 0.85
        ext.normalize()

        let candidates = [
            SpatialCandidateInput(id: "smoke-direct", label: "干净双音箱 30°", settings: dryDirect),
            SpatialCandidateInput(id: "smoke-adaptive-ref", label: "自适应参考", settings: refAdaptive),
            SpatialCandidateInput(id: "smoke-ext", label: "外化扩散+房间候选", settings: ext),
        ]
        let outcomes = try await SpatialBinauralLab.evaluate(
            candidates, weights: .preset(for: .externalization), goal: .externalization,
            sampleRate: rate, backend: .hrtfHQ, useAppleBinaural: true
        )
        try requireCheck(outcomes.count == 3, "binaural smoke expected 3 outcomes")
        var results: [SpatialEvaluatedCandidate] = []
        for o in outcomes {
            try requireCheck(o.errorMessage == nil && o.result != nil, "binaural smoke candidate failed: \(o.errorMessage ?? "nil result")")
            let r = o.result!
            let m = r.metrics
            try requireCheck(m.nonfiniteSamples == 0, "\(r.label) has nonfinite samples")
            try requireCheck(m.paClosureMaxAbs < 1e-3, "\(r.label) paClosureMaxAbs too high: \(m.paClosureMaxAbs)")
            try requireCheck(m.truePeakDbTP.isFinite && m.spectrumErrorDb.isFinite && m.meanSdrDb.isFinite && m.lateIacc.isFinite && m.azimuthErrorDeg.isFinite, "\(r.label) non-finite metrics")
            results.append(r)
            print(String(format: "  [smoke] %@: gate=%d ext=%.1f img=%.1f tim=%.1f sep=%.1f | specErr=%.2f comb=%.2f lateIACC=%.3f wrap=%.3f ILDspan=%.2f azErr=%.2f focus=%.2f SDR=%.2f dB LSR_AP=%.2f dB dBTP=%.2f closure=%.2e",
                r.label, r.scores.safetyGatePassed ? 1 : 0, r.scores.externalization, r.scores.imaging, r.scores.timbre, r.scores.separation,
                m.spectrumErrorDb, m.combResidualDb, m.lateIacc, m.wrapAroundFraction, m.frontIldSpanDb, m.azimuthErrorDeg, m.imagingFocusRatio, m.meanSdrDb, m.ambientIntoPrimaryDb, m.truePeakDbTP, m.paClosureMaxAbs))
        }

        let dry = results[0], extR = results[2]
        try requireCheck(dry.scores.externalization < extR.scores.externalization || m_lateLower(extR, dry) || extR.metrics.wrapAroundFraction > dry.metrics.wrapAroundFraction + 0.05,
                         "externalization candidate should exceed bone-dry direct in externalization cues: dry ext=\(dry.scores.externalization) cand ext=\(extR.scores.externalization), dry lateIACC=\(dry.metrics.lateIacc) cand lateIACC=\(extR.metrics.lateIacc), dry wrap=\(dry.metrics.wrapAroundFraction) cand wrap=\(extR.metrics.wrapAroundFraction)")

        let warmT0 = ProcessInfo.processInfo.systemUptime
        let warmOne = try await SpatialBinauralLab.evaluate(
            [candidates[2]], weights: .preset(for: .externalization), goal: .externalization,
            sampleRate: rate, backend: .hrtfHQ, useAppleBinaural: true
        )
        let warmOneSec = ProcessInfo.processInfo.systemUptime - warmT0
        try requireCheck(warmOne.first?.result != nil, "warm single-candidate eval failed")

        // scoreOnly job JSON round-trip
        let job = SpatialLabJob(mode: .scoreOnly, candidates: candidates, goal: .balanced, sampleRate: rate, backend: .hrtfHQ, allowAppleBinaural: true)
        let data = try JSONEncoder().encode(job)
        let decoded = try JSONDecoder().decode(SpatialLabJob.self, from: data)
        try requireCheck(decoded.mode == .scoreOnly && decoded.candidates.count == 3 && decoded.candidates[2].settings.layout == .adaptive, "scoreOnly job JSON round-trip failed")

        var logs: [String] = []
        logs.append(String(format: "Apple HRTF HQ 离线冒烟 OK：dry ext=%.1f / 自适应参考 ext=%.1f / 外化候选 ext=%.1f；lateIACC %.3f / %.3f / %.3f，wrap %.3f / %.3f / %.3f",
            dry.scores.externalization, results[1].scores.externalization, extR.scores.externalization,
            dry.metrics.lateIacc, results[1].metrics.lateIacc, extR.metrics.lateIacc,
            dry.metrics.wrapAroundFraction, results[1].metrics.wrapAroundFraction, extR.metrics.wrapAroundFraction))
        logs.append(String(format: "缓存热身后单个完整双耳候选（连续音乐 + 全部 IR/噪声探针 + 已缓存 P/A）评测耗时 %.3f s", warmOneSec))
        logs.append("scoreOnly SpatialLabJob JSON 编解码往返一致 OK")
        return logs
    }

    private static func m_lateLower(_ a: SpatialEvaluatedCandidate, _ b: SpatialEvaluatedCandidate) -> Bool {
        a.metrics.lateIacc < b.metrics.lateIacc - 0.02
    }

    private static func runAppleWorkerE2E() async throws -> String {
        var direct = SpatialSettings.modeDefaults(.directStereo)
        direct.enabled = true
        direct.sideAzimuthDeg = 30
        direct.roomEnabledAcrossLayouts = false
        direct.normalize()
        let job = SpatialLabJob(
            mode: .scoreOnly,
            candidates: [
                SpatialCandidateInput(id: "e2e-1", label: "E2E 双音箱", settings: direct),
                SpatialCandidateInput(id: "e2e-2", label: "E2E 自适应参考", settings: SpatialSettings.adaptiveReference),
            ],
            goal: .balanced, sampleRate: 48_000, backend: .hrtfHQ, allowAppleBinaural: true
        )
        final class CounterBox: @unchecked Sendable { var n = 0 }
        let counter = CounterBox()
        let t0 = ProcessInfo.processInfo.systemUptime
        let report = try await AppleWorker.runSpatialLab(job: job, timeout: 300, progress: { _ in counter.n += 1 })
        let dt = ProcessInfo.processInfo.systemUptime - t0
        try requireCheck(report.mode == .scoreOnly && report.scoredCandidates.count == 2, "AppleWorker.runSpatialLab E2E report mismatch")
        try requireCheck(counter.n > 0, "AppleWorker.runSpatialLab should deliver progress snapshots")
        return String(format: "AppleWorker E2E OK（runSpatialLab 跨进程协调 + 子进程并行 + JSON 报告解码成功，scoreOnly 2 项，progress 回调 %d 次，耗时 %.2f s）", counter.n, dt)
    }

    private static func runAppleWorkerCancellation() async throws -> String {
        let job = SpatialLabJob(
            mode: .scoreOnly,
            candidates: (0..<48).map { i in
                SpatialCandidateInput(id: "cancel-\(i)", label: "取消测试 \(i)", settings: SpatialSettings.adaptiveReference)
            },
            goal: .externalization, sampleRate: 48_000, backend: .hrtfHQ, allowAppleBinaural: true
        )
        let task = Task {
            try await AppleWorker.runSpatialLab(job: job, timeout: 300, progress: { _ in })
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        task.cancel()
        var caughtCancellation = false
        do {
            _ = try await task.value
        } catch is CancellationError {
            caughtCancellation = true
        } catch {
            throw Failure.check("AppleWorker cancellation threw unexpected error: \(error)")
        }
        try requireCheck(caughtCancellation, "AppleWorker cancellation must throw CancellationError")
        try? await Task.sleep(nanoseconds: 600_000_000)

        // Verify no surviving probe-lab-worker subprocess from the cancelled group.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "probe-lab-worker"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        let workerLeft = p.terminationStatus == 0
        try requireCheck(!workerLeft, "Cancelled group left surviving probe-lab-worker processes")
        return "AppleWorker.runSpatialLab 取消测试 OK（48 项任务运行 1.0 s 后 Task.cancel，抛出 CancellationError，pgrep 确认无残留 probe-lab-worker 进程）"
    }
}
