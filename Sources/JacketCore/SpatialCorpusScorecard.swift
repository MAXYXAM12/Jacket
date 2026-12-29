import Foundation

public struct SpatialCorpusScoreParameter: Codable, Sendable {
    public var center: Double
    public var scale: Double
    public var higherBetter: Bool

    public init(center: Double, scale: Double, higherBetter: Bool) {
        self.center = center
        self.scale = scale
        self.higherBetter = higherBetter
    }
}

public struct SpatialCorpusSubScores: Sendable {
    public var f: Double
    public var x: Double
    public var sSep: Double
    public var sWidth: Double
}

public struct SpatialCorpusAggregate: Identifiable, Sendable {
    public var id: String { candidateID }
    public var candidateID: String
    public var label: String
    public var stage: String
    public var n: Int
    public var meanF: Double
    public var meanX: Double
    public var meanSWidth: Double
    public var meanSeparationScore: Double
    public var earSpecErrDb: Double
    public var specShapeErrDb: Double
    public var combRippleDb: Double
    public var ildSpecErrDb: Double
    public var iaccOut: Double
    public var iaccDelta: Double
    public var midFidelitySnrDb: Double
    public var irDrrDb: Double
    public var irC80Db: Double
    public var irLateIacc: Double
    public var pSiSdrDb: Double
    public var lsrAPDb: Double
    public var lsrPADb: Double
    public var dryToAmbDb: Double
    public var ambToFrontDb: Double
    public var prepXRT: Double
    public var costXRT: Double
    public var safetyRate: Double
}

public enum SpatialCorpusScorecard {
    public static func logistic(_ v: Double, _ center: Double, _ scale: Double) -> Double {
        let s = max(1e-12, scale)
        let z = max(-60, min(60, (v - center) / s))
        return 100.0 / (1.0 + exp(-z))
    }

    /// Canonical raw-metric logistic calibration (computed once on Batch 1 dev pool,
    /// identical constants shared with offline report scripts). Raw metrics are never
    /// pre-negated: higherBetter alone defines direction.
    public static let defaultParameters: [String: SpatialCorpusScoreParameter] = [
        "earSpecErrDb": .init(center: 1.383251, scale: 0.298787, higherBetter: false),
        "specShapeErrDb": .init(center: 1.772795, scale: 0.444759, higherBetter: false),
        "combRippleDb": .init(center: 1.083561, scale: 0.271734, higherBetter: false),
        "ildSpecErrDb": .init(center: 1.199996, scale: 0.712485, higherBetter: false),
        "absIaccDelta": .init(center: 0.071079, scale: 0.05, higherBetter: false),
        "crestLoss": .init(center: 0.106821, scale: 0.321338, higherBetter: false),
        "pumpPos": .init(center: 0.601376, scale: 0.575049, higherBetter: false),
        "iaccOut": .init(center: 0.715136, scale: 0.1011, higherBetter: false),
        "sideMidDelta": .init(center: 0.234937, scale: 1.969518, higherBetter: true),
        "irLateIacc": .init(center: 0, scale: 0.05, higherBetter: false),
        "midFid": .init(center: 6.226099, scale: 2.499252, higherBetter: true),
        "pSiSdr": .init(center: 4.417602, scale: 2.48196, higherBetter: true),
        "lsrAP": .init(center: -6.874902, scale: 2.913779, higherBetter: false),
        "lsrPA": .init(center: -7.564131, scale: 3.507266, higherBetter: false),
        "purityDryToAmb": .init(center: -19.463824, scale: 5.608034, higherBetter: false),
        "purityAmbToFront": .init(center: -4.843271, scale: 2.166222, higherBetter: false),
    ]

    private static func rawValue(_ r: SpatialSceneEvalRecord, _ key: String) -> Double? {
        let d = r.decomposer
        let isMix = r.sceneKind == "mix" && (d?.applicable ?? false)
        switch key {
        case "absIaccDelta": return abs(r.iaccDelta)
        case "crestLoss": return max(0, -r.crestChangeDb)
        case "pumpPos": return max(0, r.pumpingRatioDb)
        case "sideMidDelta": return r.sideMidDeltaVsRefDb
        case "midFid": return r.midFidelitySnrDb
        case "pSiSdr": return isMix ? d?.pSiSdrDb : nil
        case "lsrAP": return isMix ? d?.lsrAPChannelDb : nil
        case "lsrPA": return isMix ? d?.lsrPAChannelDb : nil
        case "purityDryToAmb": return r.sceneKind == "dryOnly" && (d?.applicable ?? false) ? d?.purityFrontToAmbDb : nil
        case "purityAmbToFront": return r.sceneKind == "ambientOnly" && (d?.applicable ?? false) ? d?.purityAmbToFrontDb : nil
        case "earSpecErrDb": return r.earSpecErrDb
        case "specShapeErrDb": return r.specShapeErrDb
        case "combRippleDb": return r.combRippleDb
        case "ildSpecErrDb": return r.ildSpecErrDb
        case "iaccOut": return r.iaccOut
        case "irLateIacc": return r.irLateIacc
        default: return nil
        }
    }

    public static func score(_ r: SpatialSceneEvalRecord, parameters: [String: SpatialCorpusScoreParameter] = defaultParameters) -> SpatialCorpusSubScores {
        func sc(_ key: String) -> Double? {
            guard let p = parameters[key], let v = rawValue(r, key), v.isFinite else { return nil }
            return p.higherBetter ? logistic(v, p.center, p.scale) : logistic(-v, -p.center, p.scale)
        }
        func s50(_ v: Double?) -> Double { v ?? 50.0 }
        let domHRTF = r.outputDomain == "binauralHRTF"
        let sEar = domHRTF ? s50(sc("earSpecErrDb")) : logistic(-r.specShapeErrDb, -1.5, 0.5)
        let sShape = domHRTF ? s50(sc("specShapeErrDb")) : sEar
        let sComb = s50(sc("combRippleDb"))
        let sIld = domHRTF ? s50(sc("ildSpecErrDb")) : sShape
        let sIaccAbs = domHRTF ? s50(sc("absIaccDelta")) : 50.0
        let sCrest = s50(sc("crestLoss"))
        let sPump = s50(sc("pumpPos"))
        let f = 0.26 * sEar + 0.14 * sShape + 0.16 * sComb + 0.20 * sIld + 0.10 * sIaccAbs + 0.07 * sCrest + 0.07 * sPump

        let sWidth: Double
        let sLate: Double
        if domHRTF {
            sWidth = 0.6 * s50(sc("iaccOut")) + 0.4 * s50(sc("sideMidDelta"))
            sLate = s50(sc("irLateIacc"))
        } else {
            sWidth = s50(sc("sideMidDelta"))
            sLate = 50
        }
        let midScore = domHRTF ? s50(sc("midFid")) : 50.0
        var parts: [Double] = []
        switch r.sceneKind {
        case "mix":
            for k in ["pSiSdr", "lsrAP", "lsrPA"] { if let v = sc(k) { parts.append(v) } }
        case "dryOnly":
            if let v = sc("purityDryToAmb") { parts.append(v) }
            parts.append(midScore)
        case "ambientOnly":
            if let v = sc("purityAmbToFront") { parts.append(v) }
        default:
            parts.append(midScore)
            if domHRTF { parts.append(sIld) }
        }
        let sSep = parts.isEmpty ? 50.0 : parts.reduce(0, +) / Double(parts.count)
        let x = 0.26 * sWidth + 0.08 * sLate + 0.32 * sSep + 0.20 * midScore + 0.08 * sEar + 0.06 * sComb
        return SpatialCorpusSubScores(f: f, x: x, sSep: sSep, sWidth: sWidth)
    }

    public static func aggregate(_ records: [SpatialSceneEvalRecord], parameters: [String: SpatialCorpusScoreParameter] = defaultParameters) -> [SpatialCorpusAggregate] {
        let grouped = Dictionary(grouping: records, by: { $0.candidateID })
        func avg(_ vals: [Double]) -> Double { vals.isEmpty ? 0 : vals.reduce(0, +) / Double(vals.count) }
        return grouped.map { _, rows in
            let ss = rows.map { score($0, parameters: parameters) }
            let mixDec = rows.compactMap { r -> SpatialDecomposerMetrics? in
                (r.sceneKind == "mix" && (r.decomposer?.applicable ?? false)) ? r.decomposer : nil
            }
            let dryDec = rows.compactMap { r -> SpatialDecomposerMetrics? in
                (r.sceneKind == "dryOnly" && (r.decomposer?.applicable ?? false)) ? r.decomposer : nil
            }
            let ambDec = rows.compactMap { r -> SpatialDecomposerMetrics? in
                (r.sceneKind == "ambientOnly" && (r.decomposer?.applicable ?? false)) ? r.decomposer : nil
            }
            let r0 = rows[0]
            return SpatialCorpusAggregate(
                candidateID: r0.candidateID, label: r0.candidateLabel, stage: r0.stage, n: rows.count,
                meanF: avg(ss.map(\.f)), meanX: avg(ss.map(\.x)), meanSWidth: avg(ss.map(\.sWidth)),
                meanSeparationScore: avg(ss.map(\.sSep)),
                earSpecErrDb: avg(rows.map(\.earSpecErrDb)), specShapeErrDb: avg(rows.map(\.specShapeErrDb)),
                combRippleDb: avg(rows.map(\.combRippleDb)), ildSpecErrDb: avg(rows.map(\.ildSpecErrDb)),
                iaccOut: avg(rows.map(\.iaccOut)), iaccDelta: avg(rows.map(\.iaccDelta)),
                midFidelitySnrDb: avg(rows.map(\.midFidelitySnrDb)),
                irDrrDb: avg(rows.map(\.irDrrDb)), irC80Db: avg(rows.map(\.irC80Db)), irLateIacc: avg(rows.map(\.irLateIacc)),
                pSiSdrDb: avg(mixDec.map(\.pSiSdrDb)), lsrAPDb: avg(mixDec.map(\.lsrAPChannelDb)),
                lsrPADb: avg(mixDec.map(\.lsrPAChannelDb)),
                dryToAmbDb: avg(dryDec.map(\.purityFrontToAmbDb)), ambToFrontDb: avg(ambDec.map(\.purityAmbToFrontDb)),
                prepXRT: avg(rows.map { $0.prepSeconds / max(0.1, $0.audioSeconds) }),
                costXRT: avg(rows.map { ($0.prepSeconds + $0.renderSeconds) / max(0.1, $0.audioSeconds) }),
                safetyRate: avg(rows.map { $0.safetyPassed ? 1 : 0 })
            )
        }.sorted { $0.candidateID < $1.candidateID }
    }

    public static func paretoNonDominatedIDs(_ aggregates: [SpatialCorpusAggregate]) -> Set<String> {
        var out = Set<String>()
        for a in aggregates {
            var dominated = false
            for b in aggregates where b.candidateID != a.candidateID {
                if b.meanF >= a.meanF - 1e-9 && b.meanX >= a.meanX - 1e-9 && (b.meanF > a.meanF + 1e-9 || b.meanX > a.meanX + 1e-9) {
                    dominated = true
                    break
                }
            }
            if !dominated { out.insert(a.candidateID) }
        }
        return out
    }
}
