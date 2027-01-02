import Foundation

/// Mathematical model versions for decomposition & spatial allocation.
/// Missing `modelVersion` in older JSON decodes to `legacy`, so existing
/// presets keep their exact v0.15.4 processing chain.
public enum SpatialModelVersion {
    public static let legacy = "spatial-stack-v1"
    public static let priorAPES = "pa-ase-prior-v1"       // E5: prior-guided analytic APES hybrid
    public static let paramWiener = "pa-param-wiener-v1"  // P2: parametric Wiener with ambient share compensation (experimental)

    /// Available for new configurations. Retired engines remain decodable for old presets.
    public static let selectable = [legacy, paramWiener, priorAPES]
    public static let known = selectable

    public static func isKnown(_ value: String) -> Bool { known.contains(value) }

    public static func title(_ value: String) -> String {
        switch value {
        case priorAPES: return "方向先验 · APES（实验）"
        case paramWiener: return "环境分离 · Wiener P2（实验）"
        default: return "均衡 · 协方差 v1（默认）"
        }
    }
}

/// Experimental orthogonal feature flags. Kept in one version-tolerant
/// Codable container so adding research switches never churns top-level
/// `SpatialSettings` coding or breaks partial preset decoding.
public struct SpatialExperimentOptions: Codable, Equatable, Sendable {
    /// E6: calibration-driven constant-power panner & target-coherence ambient map.
    public var objectScene = false
    public var objectOnline = false
    public var anonymousPair = false
    public var followPairMotion = false
    public var continueObjects = false
    public var objectSend = 0.85
    public var objectSpread = 1.0
    public var nextScene = false
    public var nextMix = 0.60
    public var parametricScene = false
    /// E7: state-space subband filter/smoother prior feeding covariance analysis.
    /// 4.7: soft yaw compression past comfort zone instead of hard angle clamp.
    public var softYawLimit = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case objectScene, objectOnline, anonymousPair, followPairMotion, continueObjects, objectSend, objectSpread, nextScene, nextMix, parametricScene, softYawLimit
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        objectScene = try c.decodeIfPresent(Bool.self, forKey: .objectScene) ?? false
        followPairMotion = try c.decodeIfPresent(Bool.self,forKey:.followPairMotion) ?? false
        continueObjects = try c.decodeIfPresent(Bool.self,forKey:.continueObjects) ?? false
        anonymousPair = try c.decodeIfPresent(Bool.self, forKey: .anonymousPair) ?? false
        objectOnline = try c.decodeIfPresent(Bool.self, forKey: .objectOnline) ?? false
        objectSend = try c.decodeIfPresent(Double.self, forKey: .objectSend) ?? 0.85
        objectSpread = try c.decodeIfPresent(Double.self, forKey: .objectSpread) ?? 1
        nextScene = try c.decodeIfPresent(Bool.self, forKey: .nextScene) ?? false
        nextMix = try c.decodeIfPresent(Double.self, forKey: .nextMix) ?? 0.60
        parametricScene = try c.decodeIfPresent(Bool.self, forKey: .parametricScene) ?? false
        softYawLimit = try c.decodeIfPresent(Bool.self, forKey: .softYawLimit) ?? false
        normalize()
    }

    public mutating func normalize() {
        objectSend = objectSend.isFinite ? min(1,max(0,objectSend)) : 0.85
        objectSpread = objectSpread.isFinite ? min(1,max(0,objectSpread)) : 1
        nextMix = nextMix.isFinite ? min(1,max(0,nextMix)) : 0.60
    }
}

/// Per-layout remembered speaker pair angle. Legacy presets without this
/// object initialize all three slots from their stored `sideAzimuthDeg`, so
/// switching layouts never changes an old preset's stored angle silently.
public struct LayoutAzimuthMemory: Codable, Equatable, Sendable {
    public var direct: Double?
    public var msThree: Double?
    public var adaptive: Double?

    public init(direct: Double? = nil, msThree: Double? = nil, adaptive: Double? = nil) {
        self.direct = direct
        self.msThree = msThree
        self.adaptive = adaptive
    }

    public init(all angle: Double) {
        self.init(direct: angle, msThree: angle, adaptive: angle)
    }

    public func angle(for layout: SpatialLayout) -> Double? {
        switch layout {
        case .directStereo: return direct
        case .msThree: return msThree
        case .adaptive: return adaptive
        default: return nil
        }
    }

    public mutating func set(_ angle: Double, for layout: SpatialLayout) {
        switch layout {
        case .directStereo: direct = angle
        case .msThree: msThree = angle
        case .adaptive: adaptive = angle
        default: break
        }
    }

    public mutating func normalize() {
        direct = direct.map { $0.isFinite ? min(90, max(0, $0)) : 30 }
        msThree = msThree.map { $0.isFinite ? min(90, max(0, $0)) : 55 }
        adaptive = adaptive.map { $0.isFinite ? min(90, max(0, $0)) : 30 }
    }
}

public extension SpatialSettings {
    /// Soft yaw limiter (S14 / 4.7): linear up to 0.7*limit, then a C1-smooth
    /// exponential approach that never exceeds `limit`. Pure and testable.
    static func softLimitedYaw(_ yaw: Double, limit: Double) -> Double {
        guard yaw.isFinite, limit.isFinite, limit > 0 else { return 0 }
        let l = abs(limit), knee = 0.7 * l, a = abs(yaw)
        if a <= knee { return yaw }
        let compressed = knee + (l - knee) * (1 - exp(-(a - knee) / (l - knee)))
        return (yaw < 0 ? -1 : 1) * compressed
    }
}

public extension SpatialSettings {
    var paSelection: String {
        primaryAmbientAlgorithm == .covarianceModel ? modelVersion : primaryAmbientAlgorithm.rawValue
    }

    var savedPAModelTitle: String {
        primaryAmbientAlgorithm == .covarianceModel ? SpatialModelVersion.title(modelVersion) : primaryAmbientAlgorithm.title
    }

    var effectivePAModelTitle: String {
        guard hasPA else { return "旁路" }
        return primaryAmbientAlgorithm == .covarianceModel ? SpatialModelVersion.title(effectiveModelVersion) : primaryAmbientAlgorithm.title
    }

    mutating func selectPAModel(_ version: String) {
        guard SpatialModelVersion.selectable.contains(version) else { return }
        primaryAmbientAlgorithm = .covarianceModel
        modelVersion = version
    }
}
