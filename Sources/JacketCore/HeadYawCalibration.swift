import Foundation

/// All Jacket renderers use a listener yaw that is positive for a physical
/// right turn. Camera landmark offsets use the unmirrored image convention
/// (positive screen X is the subject's left). Headphone motion is mapped at
/// the sensor boundary. No part of this mapping depends on audio content.
public enum HeadYawCalibration {
    public static let defaultSign = -1.0
    public static func unmirrored(_ horizontal: Double, mirrored: Bool) -> Double {
        mirrored ? -horizontal : horizontal
    }
    public static func signForRightTurn(rawYaw: Double) -> Double? {
        guard rawYaw.isFinite, abs(rawYaw) >= 12 else { return nil }
        return rawYaw > 0 ? 1 : -1
    }
    public static func relativeAzimuth(world: Double, head: Double) -> Double {
        var angle = (world-head).truncatingRemainder(dividingBy:360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        return angle
    }
}

/// VNFaceObservation.yaw and the landmark offset are independent cues. Learn
/// their relative polarity only from overlapping, moderate, nonzero poses.
/// Do not silently substitute a raw Vision yaw of unknown polarity.
public struct CameraYawResolver {
    private var score = 0
    private var fallbackSign: Double?
    private var scale = 1.0
    public private(set) var last: Double?
    public private(set) var trustedCue = false
    public var verified: Bool { fallbackSign != nil }
    public init() {}
    public mutating func reset(keepPolarity: Bool = false) {
        last=nil
        trustedCue=false
        scale=1
        if !keepPolarity { fallbackSign=nil; score=0 }
    }

    // Relative nose offset and relative Vision yaw must use the same zero.
    // A mirrored connection must be normalized before reaching here.
    public mutating func resolve(nose: Double?, baseline: Double, visionYaw: Double?, dt: Double) -> Double {
        let landmark = nose.flatMap { x -> Double? in
            guard x.isFinite, baseline.isFinite else { return nil }
            return asin(min(0.95,max(-0.95,(x-baseline)*1.6)))*180/Double.pi
        }
        let vision=visionYaw.flatMap { $0.isFinite ? $0 : nil }
        if let a=landmark, let b=vision, abs(a)>=7, abs(a)<=48, abs(b)>=7, abs(b)<=60 {
            let agreement = a*b > 0 ? 1 : -1
            let ratio=abs(a/b)
            if ratio>=0.4 && ratio<=2.5 {
                if fallbackSign == nil {
                    score=min(8,max(-8,score+agreement))
                    if abs(score)>=6 { fallbackSign=score>0 ? 1 : -1 }
                }
                if let sign=fallbackSign, a*b*sign>0 {
                    scale += 0.07*(min(1.6,max(0.6,ratio))-scale)
                }
            }
        }
        let aligned=vision.flatMap { b in fallbackSign.map { $0*b*scale } }
        let estimate: Double
        let reliableLandmark: Bool
        if let a=landmark {
            // Strong disagreement at a large turn is unreliable. Hold the
            // last direction rather than flipping on a partial-face frame.
            if let b=aligned, abs(a)>12, abs(b)>12, a*b<0 {
                estimate=last ?? a; reliableLandmark=false; trustedCue=false
            } else {
                estimate=a; reliableLandmark=true; trustedCue=true
            }
        } else {
            estimate=aligned ?? last ?? 0; reliableLandmark=false; trustedCue=aligned != nil
        }
        let bounded=min(90,max(-90,estimate))
        let result: Double
        if let last {
            let step=(reliableLandmark ? 420.0 : 120.0)*min(0.1,max(0.001,dt.isFinite ? dt : 1.0/30))
            result=last+min(step,max(-step,bounded-last))
        } else { result=bounded }
        // No trusted cue at startup must not establish a fake zero as the
        // previous observation.
        if landmark != nil || aligned != nil || last != nil { last=result }
        return result
    }
}
