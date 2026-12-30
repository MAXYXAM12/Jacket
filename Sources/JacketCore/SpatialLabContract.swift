import Foundation

// MARK: - Goal weights and scorecards

public enum SpatialLabGoal: String, Codable, CaseIterable, Sendable {
    case externalization
    case fidelity
    case balanced
    case centerLock

    public var title: String {
        switch self {
        case .externalization: return "外部化 · 宽场高分离"
        case .fidelity: return "算法与保真最优"
        case .balanced: return "均衡日常聆听"
        case .centerLock: return "中心结像稳定"
        }
    }

    public var detail: String {
        switch self {
        case .externalization: return "声场探出头外、结像清晰透明、分离度高，同时约束梳状染色与音色偏移。"
        case .fidelity: return "优先最小化音色改变、主声失真和耳间线索偏移，追求最接近参考的双耳还原。"
        case .balanced: return "在外部空间感、结像清晰度与音色自然度之间取折中。"
        case .centerLock: return "专注中心人声不左右偏、转头时钉住不漂，同时约束 L/C/R 窄化宽度与音色染色。"
        }
    }
}

public struct SpatialScoreWeights: Codable, Equatable, Sendable {
    public var imaging: Double
    public var externalization: Double
    public var separation: Double
    public var timbre: Double
    public var stability: Double

    public init(imaging: Double, externalization: Double, separation: Double, timbre: Double, stability: Double) {
        self.imaging = max(0, imaging)
        self.externalization = max(0, externalization)
        self.separation = max(0, separation)
        self.timbre = max(0, timbre)
        self.stability = max(0, stability)
    }

    public static func preset(for goal: SpatialLabGoal) -> SpatialScoreWeights {
        switch goal {
        case .externalization:
            return SpatialScoreWeights(imaging: 0.25, externalization: 0.27, separation: 0.19, timbre: 0.19, stability: 0.10)
        case .fidelity:
            return SpatialScoreWeights(imaging: 0.16, externalization: 0.04, separation: 0.22, timbre: 0.46, stability: 0.12)
        case .balanced:
            return SpatialScoreWeights(imaging: 0.22, externalization: 0.18, separation: 0.19, timbre: 0.28, stability: 0.13)
        case .centerLock:
            return SpatialScoreWeights(imaging: 0.34, externalization: 0.06, separation: 0.12, timbre: 0.14, stability: 0.34)
        }
    }

    public func normalized() -> SpatialScoreWeights {
        let sum = imaging + externalization + separation + timbre + stability
        guard sum.isFinite, sum > 1e-9 else { return .preset(for: .balanced) }
        return SpatialScoreWeights(
            imaging: imaging / sum,
            externalization: externalization / sum,
            separation: separation / sum,
            timbre: timbre / sum,
            stability: stability / sum
        )
    }
}

// MARK: - Raw measurements

public struct SpatialMetricVector: Codable, Equatable, Sendable {
    public var spectrumErrorDb: Double = 0
    public var spectrumP90ErrorDb: Double = 0
    public var spectrumMaxErrorDb: Double = 0
    public var combResidualDb: Double = 0
    public var deepestNotchDb: Double = 0
    public var slopeErrorDbPerOct: Double = 0
    public var trebleChangeDb: Double = 0
    public var transientCrestLossDb: Double = 0
    public var absLoudnessTrimDb: Double = 0

    public var meanSdrDb: Double = 0
    public var primarySdrDb: Double = 0
    public var ambientSdrDb: Double = 0
    public var meanSiSdrDb: Double = 0
    public var primarySiSdrDb: Double = 0
    public var ambientSiSdrDb: Double = 0
    public var ambientIntoPrimaryDb: Double = 0
    public var primaryIntoAmbientDb: Double = 0
    public var dsrDb: Double = 0
    public var ambientToFrontLeakDb: Double = 0
    public var dryToAmbientLeakDb: Double = 0
    public var paClosureMaxAbs: Double = 0
    public var stereoIsolationDb: Double = 40
    public var ambientSendCompleteness: Double = 1
    public var musicIaccShift: Double = 0

    public var earlyIacc: Double = 1
    public var lateIacc: Double = 1
    public var frontIldSpanDb: Double = 0
    public var azimuthErrorDeg: Double = 0
    public var imagingFocusRatio: Double = 0
    public var wrapAroundFraction: Double = 0
    public var centerIldAbsDb: Double = 0
    public var centerOffsetDeg: Double = 0
    public var centerSignedOffsetDeg: Double = 0
    public var staticWorldLockRmsDeg: Double = 0
    public var headDriftRmsDeg: Double = 0
    public var headDriftP95Deg: Double = 0
    public var centerWidthNarrowDb: Double = 0
    public var sideMidVsRefDb: Double = 0
    public var drrDb: Double?
    public var c80Db: Double?
    public var rt60Seconds: Double?

    public var truePeakDbTP: Double = -120
    public var monoLossDb: Double = 0
    public var nonfiniteSamples: Int = 0
    public var processingRatio: Double = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ fallback: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? fallback }
        spectrumErrorDb = d(.spectrumErrorDb, 0)
        spectrumP90ErrorDb = d(.spectrumP90ErrorDb, 0)
        spectrumMaxErrorDb = d(.spectrumMaxErrorDb, 0)
        combResidualDb = d(.combResidualDb, 0)
        deepestNotchDb = d(.deepestNotchDb, 0)
        slopeErrorDbPerOct = d(.slopeErrorDbPerOct, 0)
        trebleChangeDb = d(.trebleChangeDb, 0)
        transientCrestLossDb = d(.transientCrestLossDb, 0)
        absLoudnessTrimDb = d(.absLoudnessTrimDb, 0)
        meanSdrDb = d(.meanSdrDb, 0)
        primarySdrDb = d(.primarySdrDb, 0)
        ambientSdrDb = d(.ambientSdrDb, 0)
        meanSiSdrDb = d(.meanSiSdrDb, 0)
        primarySiSdrDb = d(.primarySiSdrDb, 0)
        ambientSiSdrDb = d(.ambientSiSdrDb, 0)
        ambientIntoPrimaryDb = d(.ambientIntoPrimaryDb, 0)
        primaryIntoAmbientDb = d(.primaryIntoAmbientDb, 0)
        dsrDb = d(.dsrDb, 0)
        ambientToFrontLeakDb = d(.ambientToFrontLeakDb, 0)
        dryToAmbientLeakDb = d(.dryToAmbientLeakDb, 0)
        paClosureMaxAbs = d(.paClosureMaxAbs, 0)
        stereoIsolationDb = d(.stereoIsolationDb, 40)
        ambientSendCompleteness = d(.ambientSendCompleteness, 1)
        musicIaccShift = d(.musicIaccShift, 0)
        earlyIacc = d(.earlyIacc, 1)
        lateIacc = d(.lateIacc, 1)
        frontIldSpanDb = d(.frontIldSpanDb, 0)
        azimuthErrorDeg = d(.azimuthErrorDeg, 0)
        imagingFocusRatio = d(.imagingFocusRatio, 0)
        wrapAroundFraction = d(.wrapAroundFraction, 0)
        centerIldAbsDb = d(.centerIldAbsDb, 0)
        centerOffsetDeg = d(.centerOffsetDeg, 0)
        centerSignedOffsetDeg = d(.centerSignedOffsetDeg, 0)
        staticWorldLockRmsDeg = d(.staticWorldLockRmsDeg, 0)
        headDriftRmsDeg = d(.headDriftRmsDeg, 0)
        headDriftP95Deg = d(.headDriftP95Deg, 0)
        centerWidthNarrowDb = d(.centerWidthNarrowDb, 0)
        sideMidVsRefDb = d(.sideMidVsRefDb, 0)
        drrDb = try c.decodeIfPresent(Double.self, forKey: .drrDb)
        c80Db = try c.decodeIfPresent(Double.self, forKey: .c80Db)
        rt60Seconds = try c.decodeIfPresent(Double.self, forKey: .rt60Seconds)
        truePeakDbTP = d(.truePeakDbTP, -120)
        monoLossDb = d(.monoLossDb, 0)
        nonfiniteSamples = (try? c.decodeIfPresent(Int.self, forKey: .nonfiniteSamples)) ?? 0
        processingRatio = d(.processingRatio, 0)
    }
}

public struct SpatialScoreCard: Codable, Equatable, Sendable {
    public var imaging: Double
    public var externalization: Double
    public var separation: Double
    public var timbre: Double
    public var stability: Double
    public var safety: Double
    public var safetyGatePassed: Bool
    public var gateFailures: [String]
    public var warnings: [String]
    public var summaryLines: [String]

    public init(imaging: Double, externalization: Double, separation: Double, timbre: Double, stability: Double, safety: Double, safetyGatePassed: Bool, gateFailures: [String], warnings: [String], summaryLines: [String]) {
        self.imaging = imaging
        self.externalization = externalization
        self.separation = separation
        self.timbre = timbre
        self.stability = stability
        self.safety = safety
        self.safetyGatePassed = safetyGatePassed
        self.gateFailures = gateFailures
        self.warnings = warnings
        self.summaryLines = summaryLines
    }

    public func weightedScore(weights rawWeights: SpatialScoreWeights) -> Double {
        guard safetyGatePassed else { return 0 }
        let w = rawWeights.normalized()
        let raw = imaging * w.imaging + externalization * w.externalization + separation * w.separation + timbre * w.timbre + stability * w.stability
        return max(0, min(100, raw * (0.5 + 0.5 * (safety / 100))))
    }

    public func score(for goal: SpatialLabGoal) -> Double {
        weightedScore(weights: .preset(for: goal))
    }
}

// MARK: - Static parameter lint

public enum SpatialCheckSeverity: String, Codable, Sendable {
    case pass, info, warning, error
}

public struct SpatialStaticCheck: Codable, Equatable, Sendable {
    public var id: String
    public var severity: SpatialCheckSeverity
    public var title: String
    public var detail: String
    public var suggestion: String

    public init(id: String, severity: SpatialCheckSeverity, title: String, detail: String, suggestion: String = "") {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
    }
}

// MARK: - Candidate evaluation contract

public struct SpatialCandidateInput: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var settings: SpatialSettings
    public var preset: ListeningPreset?

    public init(id: String = UUID().uuidString, label: String, settings: SpatialSettings, preset: ListeningPreset? = nil) {
        self.id = id
        self.label = label
        self.settings = settings
        self.preset = preset
    }
}

public struct SpatialEvaluatedCandidate: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var settings: SpatialSettings
    public var preset: ListeningPreset?
    public var metrics: SpatialMetricVector
    public var scores: SpatialScoreCard
    public var staticChecks: [SpatialStaticCheck]
    public var dspSummary: String
    public var notes: [String]

    public init(id: String, label: String, settings: SpatialSettings, preset: ListeningPreset?, metrics: SpatialMetricVector, scores: SpatialScoreCard, staticChecks: [SpatialStaticCheck], dspSummary: String, notes: [String]) {
        self.id = id
        self.label = label
        self.settings = settings
        self.preset = preset
        self.metrics = metrics
        self.scores = scores
        self.staticChecks = staticChecks
        self.dspSummary = dspSummary
        self.notes = notes
    }
}

public struct SpatialCandidateEvalOutcome: Codable, Sendable {
    public var candidateID: String
    public var result: SpatialEvaluatedCandidate?
    public var errorMessage: String?

    public init(candidateID: String, result: SpatialEvaluatedCandidate?, errorMessage: String?) {
        self.candidateID = candidateID
        self.result = result
        self.errorMessage = errorMessage
    }
}

// MARK: - Jobs, requests and reports

public enum SpatialLabMode: String, Codable, Sendable {
    case scoreOnly
    case optimize
}

public enum SpatialSearchBudget: String, Codable, CaseIterable, Sendable {
    case fast
    case standard
    case deep

    public var title: String {
        switch self {
        case .fast: return "快速（约 1 分钟内）"
        case .standard: return "标准（约 2–4 分钟）"
        case .deep: return "深入（约 6–12 分钟）"
        }
    }
}

public struct SpatialOptimizationRequest: Codable, Equatable, Sendable {
    public var goal: SpatialLabGoal
    public var weights: SpatialScoreWeights
    public var budget: SpatialSearchBudget
    public var sampleRate: Double
    public var backend: SpatialBackend
    public var lockLayout: Bool
    public var allowedLayouts: [SpatialLayout]
    public var baseSettings: SpatialSettings
    public var baselineCandidates: [SpatialCandidateInput]
    public var optimizeSrc: Bool
    public var includeRefinement: Bool
    public var allowAppleBinaural: Bool
    public var workerCount: Int
    public var maxStage2Candidates: Int
    public var seed: UInt64

    public init(
        goal: SpatialLabGoal,
        weights: SpatialScoreWeights? = nil,
        budget: SpatialSearchBudget = .fast,
        sampleRate: Double = 48_000,
        backend: SpatialBackend = .hrtfHQ,
        lockLayout: Bool = false,
        allowedLayouts: [SpatialLayout] = [.adaptive, .directStereo],
        baseSettings: SpatialSettings? = nil,
        baselineCandidates: [SpatialCandidateInput] = [],
        optimizeSrc: Bool = false,
        includeRefinement: Bool = false,
        allowAppleBinaural: Bool = true,
        workerCount: Int = 0,
        maxStage2Candidates: Int = 0,
        seed: UInt64 = 20261229
    ) {
        self.goal = goal
        self.weights = (weights ?? .preset(for: goal)).normalized()
        self.budget = budget
        self.sampleRate = sampleRate
        self.backend = backend
        self.lockLayout = lockLayout
        self.allowedLayouts = allowedLayouts.isEmpty ? [.adaptive] : allowedLayouts
        self.baseSettings = baseSettings ?? SpatialSettings.firstLaunchDefaults
        self.baselineCandidates = baselineCandidates
        self.optimizeSrc = optimizeSrc
        self.includeRefinement = includeRefinement
        self.allowAppleBinaural = allowAppleBinaural
        self.workerCount = workerCount
        self.maxStage2Candidates = maxStage2Candidates
        self.seed = seed
    }
}

public struct SpatialLabJob: Codable, Sendable {
    public var schemaVersion: Int
    public var mode: SpatialLabMode
    public var candidates: [SpatialCandidateInput]
    public var goal: SpatialLabGoal
    public var sampleRate: Double
    public var backend: SpatialBackend
    public var allowAppleBinaural: Bool
    public var optimization: SpatialOptimizationRequest?

    public init(mode: SpatialLabMode, candidates: [SpatialCandidateInput] = [], goal: SpatialLabGoal = .balanced, sampleRate: Double = 48_000, backend: SpatialBackend = .hrtfHQ, allowAppleBinaural: Bool = true, optimization: SpatialOptimizationRequest? = nil) {
        self.schemaVersion = 1
        self.mode = mode
        self.candidates = candidates
        self.goal = goal
        self.sampleRate = sampleRate
        self.backend = backend
        self.allowAppleBinaural = allowAppleBinaural
        self.optimization = optimization
    }
}

public struct SpatialWorkerSliceJob: Codable, Sendable {
    public var candidates: [SpatialCandidateInput]
    public var weights: SpatialScoreWeights
    public var goal: SpatialLabGoal
    public var sampleRate: Double
    public var backend: SpatialBackend
    public var useAppleBinaural: Bool
    public var devSeedOffset: UInt64

    public init(candidates: [SpatialCandidateInput], weights: SpatialScoreWeights, goal: SpatialLabGoal, sampleRate: Double, backend: SpatialBackend, useAppleBinaural: Bool, devSeedOffset: UInt64 = 0) {
        self.candidates = candidates
        self.weights = weights
        self.goal = goal
        self.sampleRate = sampleRate
        self.backend = backend
        self.useAppleBinaural = useAppleBinaural
        self.devSeedOffset = devSeedOffset
    }
}

public struct SpatialLabProgress: Codable, Sendable {
    public var stage: String
    public var stageTitle: String
    public var completed: Int
    public var total: Int
    public var currentBestScore: Double?
    public var message: String

    public init(stage: String, stageTitle: String, completed: Int, total: Int, currentBestScore: Double? = nil, message: String = "") {
        self.stage = stage
        self.stageTitle = stageTitle
        self.completed = completed
        self.total = total
        self.currentBestScore = currentBestScore
        self.message = message
    }
}

public struct SpatialOptimizationResult: Codable, Sendable {
    public var goal: SpatialLabGoal
    public var weights: SpatialScoreWeights
    public var baseline: SpatialEvaluatedCandidate?
    public var baselineCandidates: [SpatialEvaluatedCandidate]
    public var finalists: [SpatialEvaluatedCandidate]
    public var devTop: [SpatialEvaluatedCandidate]
    public var allScored: [SpatialEvaluatedCandidate]
    public var heldOutConfirmed: Bool
    public var stage1EvaluatedCount: Int
    public var stage2EvaluatedCount: Int
    public var elapsedSeconds: Double
    public var usedAppleBinaural: Bool
    public var spatialMixerAvailable: Bool
    public var environmentSummary: String
    public var methodNotes: [String]

    public init(goal: SpatialLabGoal, weights: SpatialScoreWeights, baseline: SpatialEvaluatedCandidate?, baselineCandidates: [SpatialEvaluatedCandidate], finalists: [SpatialEvaluatedCandidate], devTop: [SpatialEvaluatedCandidate], allScored: [SpatialEvaluatedCandidate], heldOutConfirmed: Bool, stage1EvaluatedCount: Int, stage2EvaluatedCount: Int, elapsedSeconds: Double, usedAppleBinaural: Bool, spatialMixerAvailable: Bool, environmentSummary: String, methodNotes: [String]) {
        self.goal = goal
        self.weights = weights
        self.baseline = baseline
        self.baselineCandidates = baselineCandidates
        self.finalists = finalists
        self.devTop = devTop
        self.allScored = allScored
        self.heldOutConfirmed = heldOutConfirmed
        self.stage1EvaluatedCount = stage1EvaluatedCount
        self.stage2EvaluatedCount = stage2EvaluatedCount
        self.elapsedSeconds = elapsedSeconds
        self.usedAppleBinaural = usedAppleBinaural
        self.spatialMixerAvailable = spatialMixerAvailable
        self.environmentSummary = environmentSummary
        self.methodNotes = methodNotes
    }
}

public struct SpatialLabReport: Codable, Sendable {
    public var schemaVersion: Int
    public var createdAt: String
    public var mode: SpatialLabMode
    public var goal: SpatialLabGoal
    public var osBuild: String
    public var spatialMixerAvailable: Bool
    public var sampleRate: Double
    public var backendRaw: String
    public var scoredCandidates: [SpatialEvaluatedCandidate]
    public var optimization: SpatialOptimizationResult?
    public var notes: [String]

    public init(mode: SpatialLabMode, goal: SpatialLabGoal, osBuild: String, spatialMixerAvailable: Bool, sampleRate: Double, backendRaw: String, scoredCandidates: [SpatialEvaluatedCandidate], optimization: SpatialOptimizationResult?, notes: [String]) {
        self.schemaVersion = 1
        self.createdAt = ISO8601DateFormatter().string(from: Date())
        self.mode = mode
        self.goal = goal
        self.osBuild = osBuild
        self.spatialMixerAvailable = spatialMixerAvailable
        self.sampleRate = sampleRate
        self.backendRaw = backendRaw
        self.scoredCandidates = scoredCandidates
        self.optimization = optimization
        self.notes = notes
    }
}

// MARK: - Shared scoring helper

public extension SpatialScoreCard {
    static func make(from m: SpatialMetricVector, hasGroundTruthPA: Bool, staticChecks: [SpatialStaticCheck]) -> SpatialScoreCard {
        func clamp100(_ v: Double) -> Double { min(100, max(0, v)) }
        let timbre = clamp100(100 - m.spectrumErrorDb * 9 - max(0, m.combResidualDb - 1.5) * 5 - max(0, m.deepestNotchDb - 4) * 1.5 - m.slopeErrorDbPerOct * 6 - abs(m.trebleChangeDb) * 3 - max(0, m.transientCrestLossDb) * 4)
        let imaging = clamp100(100 - m.azimuthErrorDeg * 4 - m.centerOffsetDeg * 5 - m.staticWorldLockRmsDeg * 4 - m.centerIldAbsDb * 2 - max(0, 18 - m.frontIldSpanDb) * 2.5 + (m.imagingFocusRatio - 0.5) * 20 - m.musicIaccShift * 60)
        let drrTerm = m.drrDb.map { 8 - min(8, abs($0 - 10) * 1.6) } ?? 0
        let ext = clamp100(30 + (1 - m.lateIacc) * 60 + m.wrapAroundFraction * 30 + drrTerm - max(0, m.combResidualDb - 3) * 6 - m.centerWidthNarrowDb * 2)
        let sep: Double
        if hasGroundTruthPA {
            let sdrRef = m.meanSiSdrDb != 0 ? m.meanSiSdrDb : m.meanSdrDb
            let lsrAdj = max(-10, min(8, (-14.0 - m.ambientIntoPrimaryDb) * 1.5))
            let purAdj = max(-14, min(8, (-8.0 - m.ambientToFrontLeakDb) * 2.0))
            let dsrAdj = max(-8, min(4, (-16.5 - m.dsrDb) * 1.2))
            let pLeakPen = max(0, m.primaryIntoAmbientDb + 30.0) * 1.5
            let dryPen = max(0, m.dryToAmbientLeakDb + 80.0) * 0.5
            sep = clamp100(62 + (sdrRef - 10.0) * 10.0 + lsrAdj + purAdj + dsrAdj - pLeakPen - dryPen)
        } else {
            sep = clamp100(m.stereoIsolationDb * 1.25 - m.musicIaccShift * 70 - max(0, m.combResidualDb - 2.0) * 5 - max(0, m.absLoudnessTrimDb - 3) * 3)
        }
        let monoPenalty = m.monoLossDb < -3 ? min(35, (-m.monoLossDb - 3) * 6) : 0
        let stability = clamp100(100 - monoPenalty - max(0, m.absLoudnessTrimDb - 3) * 2 - m.headDriftRmsDeg * 0.45 - m.headDriftP95Deg * 0.2 - m.staticWorldLockRmsDeg * 3 - m.centerWidthNarrowDb * 2.5)
        var gates: [String] = []
        if m.nonfiniteSamples > 0 { gates.append("输出包含 \(m.nonfiniteSamples) 个非有限采样") }
        if m.paClosureMaxAbs > 1e-3 { gates.append(String(format: "P/A 互补重构误差过大（%.2e）", m.paClosureMaxAbs)) }
        if m.monoLossDb < -18 { gates.append(String(format: "单声道折叠功率损失 %.1f dB（反相抵消风险）", m.monoLossDb)) }
        for c in staticChecks where c.severity == .error {
            gates.append(c.title)
        }
        let gateOK = gates.isEmpty
        let safety = gateOK ? clamp100(100 - max(0, m.monoLossDb + 3) * 3) : max(0, 40 - Double(gates.count) * 10)
        var warnings = staticChecks.filter { $0.severity == .warning }.map { $0.title }
        if m.absLoudnessTrimDb > 1.0 {
            warnings.append(String(format: "与参考等响需衰减 %.2f dB（静态余量或电平偏移）", m.absLoudnessTrimDb))
        }
        if m.centerOffsetDeg > 2.5 {
            warnings.append(String(format: "静态中心声像偏角 %.1f°（>2.5°）", m.centerOffsetDeg))
        }
        if m.headDriftRmsDeg > 8 {
            warnings.append(String(format: "转头时声像漂移 RMS %.1f°（>8°，检查头动追踪开关与滤波延迟）", m.headDriftRmsDeg))
        }
        if m.centerWidthNarrowDb > 2.0 {
            warnings.append(String(format: "侧向宽度比参考窄化 %.1f dB（可用侧向环境发送或房间轻混响补偿）", m.centerWidthNarrowDb))
        }
        var lines: [String] = []
        lines.append(String(format: "中心偏角 %.1f° · 头位锁定误差 %.1f° · 转头漂移 %.1f°", m.centerOffsetDeg, m.staticWorldLockRmsDeg, m.headDriftRmsDeg))
        if ext >= 72 { lines.append(String(format: "头外空间与去相关表现突出（晚场 IACC %.2f）", m.lateIacc)) }
        if imaging >= 72 { lines.append(String(format: "定位与声像聚焦准确（方向偏差 %.1f°）", m.azimuthErrorDeg)) }
        if timbre >= 78 { lines.append(String(format: "音色透明度高（等响频响偏差 %.2f dB）", m.spectrumErrorDb)) }
        if sep >= 72 && hasGroundTruthPA { lines.append(String(format: "P/A 分离纯净（平均 SDR %.1f dB）", m.meanSdrDb)) }
        if lines.count == 1 {
            lines.append(String(format: "外部化 %.0f / 结像 %.0f / 保真 %.0f / 分离 %.0f", ext, imaging, timbre, sep))
        }
        return SpatialScoreCard(
            imaging: imaging, externalization: ext, separation: sep, timbre: timbre, stability: stability, safety: safety,
            safetyGatePassed: gateOK, gateFailures: gates, warnings: warnings, summaryLines: Array(lines.prefix(3))
        )
    }
}
