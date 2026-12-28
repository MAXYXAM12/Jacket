import AVFoundation
import Foundation
import JacketCore

func checkHeadYawCalibration() throws {
    func nose(_ degrees:Double)->Double { sin(degrees*Double.pi/180)/1.6 }
    for mirrored in [false,true] {
        let right=HeadYawCalibration.unmirrored((mirrored ? -1:1)*nose(-30),mirrored:mirrored)
        var resolver=CameraYawResolver()
        let angle=resolver.resolve(nose:right,baseline:0,visionYaw:nil,dt:1/30)
        try expect(abs(angle+30)<0.01 && resolver.trustedCue,"physical right, normalized camera")
        try expect(angle*HeadYawCalibration.defaultSign>0,"positive listener yaw")
    }
    for polarity in [-1.0,1.0] {
        for angle in [-30.0,30.0] {
            var resolver=CameraYawResolver()
            _=resolver.resolve(nose:nil,baseline:0,visionYaw:angle,dt:1/30)
            try expect(resolver.last==nil && !resolver.trustedCue,"unknown fallback must not establish pose")
            _=resolver.resolve(nose:nose(angle),baseline:0,visionYaw:nil,dt:1/30)
            let held=resolver.resolve(nose:nil,baseline:0,visionYaw:-angle,dt:1/30)
            try expect(abs(held-angle)<0.001 && !resolver.trustedCue,"unverified fallback holds pose")
            for _ in 0..<8 {
                _=resolver.resolve(nose:nose(angle),baseline:0,visionYaw:angle*polarity,dt:1/30)
            }
            try expect(resolver.verified,"learn fallback polarity")
            let fallback=resolver.resolve(nose:nil,baseline:0,visionYaw:angle*polarity,dt:1/30)
            try expect(abs(fallback-angle)<0.001 && resolver.trustedCue,"fallback matches landmark")
            let disagreement=resolver.resolve(nose:nose(-angle),baseline:0,visionYaw:angle*polarity,dt:1/30)
            try expect(abs(disagreement-angle)<0.001 && !resolver.trustedCue,"contradictory cues hold")
            let lost=resolver.resolve(nose:nil,baseline:0,visionYaw:nil,dt:1/30)
            try expect(abs(lost-angle)<0.001 && !resolver.trustedCue,"loss holds pose")
            resolver.reset(keepPolarity:true)
            try expect(resolver.verified && resolver.last==nil && !resolver.trustedCue,"recenter preserves polarity")
        }
    }
    try expect(HeadYawCalibration.relativeAzimuth(world:0,head:30)==(-30),"front stays in world")
    try expect(HeadYawCalibration.relativeAzimuth(world:30,head:30)==0,"right speaker straight ahead")
    try expect(HeadYawCalibration.relativeAzimuth(world:-170,head:40)==150,"rear wraps correctly")
    try expect(HeadYawCalibration.signForRightTurn(rawYaw:8)==nil,"small head turn rejected")
    try expect(HeadYawCalibration.signForRightTurn(rawYaw:-25)==(-1),"guided negative")
    try expect(HeadYawCalibration.signForRightTurn(rawYaw:25)==1,"guided positive")
    var s=try JSONDecoder().decode(SpatialSettings.self,from:Data(#"{"yawSign":1}"#.utf8))
    s.trackerSource = .visionCamera
    try expect(s.effectiveYawSign == HeadYawCalibration.defaultSign,"old music preset does not flip yaw")
    s.next.setYawOverride(1,for:.visionCamera)
    let roundtrip=try JSONDecoder().decode(SpatialSettings.self,from:JSONEncoder().encode(s))
    try expect(roundtrip.effectiveYawSign==1,"local direction persists")
    try expect(s.withoutYawCalibration().effectiveYawSign == -1,"export excludes calibration")
    try expect(SpatialSettings().preservingYawCalibration(from:s).next.yawOverride(for:.visionCamera)==1,"preset retains local mapping")
    s.trackerSource = .airPodsMotion
    try expect(s.effectiveYawSign == -1,"other source independent")
    s.enabled=true; s.layout = .adaptive; s.trackingEnabled=true; s.smoothing=1
    if AppleCapabilities.spatialMixer { try MainActor.assumeIsolated {
        let renderer=SpatialRenderer(engine:AVAudioEngine())
        renderer.apply(s)
        renderer.ingestPose(yaw:-30,pitch:0,roll:0)
        try expect(renderer.listenerYawDegrees==30,"physical right reaches listener")
        renderer.restoreListener()
        try expect(renderer.listenerYawDegrees==30,"song/graph scheduling retains pose")
        renderer.resetListener()
        try expect(renderer.listenerYawDegrees==0,"explicit recenter")
        print("PASS  listener node and restore")
    } } else { print("SKIP  Apple 空间混音组件不可用，无法实测 listener 节点") }
    print("PASS  头动方向：镜像/双姿态来源/信号丢失/曲目无关校准")
}
