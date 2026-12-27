import Foundation

/// Sensor time shares the monotonic host clock with the audio renderer.
public struct PoseTiming: Sendable {
    let captured, processing, rawYaw: Double
    let reliable: Bool
    public init(captured:Double,processing:Double,rawYaw:Double,reliable:Bool) {
        self.captured=captured; self.processing=processing
        self.rawYaw=rawYaw; self.reliable=reliable
    }
}

/// The current pose remains the reference. Extrapolate yaw only when
/// successive samples agree about speed and direction.
public struct HeadPrediction {
    private var previous:(Double,Double,Double)?
    private var velocity=0.0
    public private(set) var offset=0.0
    public private(set) var horizon=0.0
    public private(set) var filterLag=0.0
    public init() {}
    public mutating func predict(filtered:Double, timing:PoseTiming, now:Double, outputDelay:Double, limitMS:Double)->Double {
        let age=now-timing.captured
        offset=0; horizon=0; filterLag=0
        guard timing.reliable,filtered.isFinite,timing.rawYaw.isFinite,age.isFinite,age>=0,age<0.14,
              limitMS.isFinite,limitMS>0 else { previous=nil; velocity=0; return filtered }
        defer { previous=(timing.captured,timing.rawYaw,filtered) }
        guard let last=previous else { return filtered }
        let dt=timing.captured-last.0
        guard dt>=0.004,dt<=0.10 else { velocity=0; return filtered }
        let speed=(filtered-last.2)/dt, raw=(timing.rawYaw-last.1)/dt
        guard abs(raw)>5,abs(speed)>4,abs(raw)<480,abs(speed)<360,raw*speed>0 else {
            velocity=0; return filtered
        }
        let old=velocity
        velocity=old*speed<=0 ? speed : old*0.38+speed*0.62
        guard speed*old>0 else { return filtered }
        let confidence=max(0,1-abs(speed-old)/max(32,abs(old)*1.3))
        filterLag=min(0.030,max(0,(timing.rawYaw-filtered)/velocity))
        let latency=outputDelay.isFinite ? min(0.1,max(0,outputDelay)) : 0
        horizon=min(0.045,limitMS*0.001,age+filterLag+latency)*confidence
        offset=max(-5,min(5,velocity*horizon))
        return filtered+offset
    }
}
