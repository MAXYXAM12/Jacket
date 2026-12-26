import Foundation
import JacketCore
import AVFoundation

func checkRelease101() throws {
    func compare(_ tag:String, _ current:String, preview: Bool = false) throws -> Bool? {
        let json = #"{"tag_name":"\#(tag)","draft":false,"prerelease":\#(preview)}"#
        return try JSONDecoder().decode(JacketRelease.self,from:Data(json.utf8)).isNewer(than:current)
    }
    try expect(try compare("v0.11.0","0.10.1") == true, "0.11.0 stable upgrade")
    try expect(try compare("v0.11.0","0.11.0") == false, "0.11.0 installed")
    try expect(try compare("v0.10.1","0.9.9") == true, "minor version")
    try expect(try compare("v0.10.10","0.10.2") == true, "patch comparison")
    try expect(try compare("v0.10.1","0.10.1") == false, "self update")
    try expect(try compare("v0.9.5","0.10.1") == false, "downgrade")
    try expect(try compare("v0.11.0","0.10.1",preview:true) == nil, "prerelease")
    try expect(try compare("v0.11.0/test","0.10.1") == nil, "malformed tag")
    print("PASS  stable update version comparison")

    var previous: Double? = nil, biggest = 0.0
    for i in 0...90 {
        let angle = Double(i)/3
        let nose = sin(angle * .pi / 180)/1.6
        let measured = FacePoseTracker.continuousYaw(nose:nose,baseline:0,
            fallback:(angle/15).rounded()*15,previous:previous,dt:1.0/30)
        biggest = max(biggest,abs(measured-(previous ?? measured)))
        previous = measured
    }
    try expect(biggest < 0.34, "stepwise camera yaw")
    let reacquire = FacePoseTracker.continuousYaw(nose:nil,baseline:0,fallback:-30,previous:30,dt:1.0/30)
    try expect(reacquire >= 26, "lost landmarks jumped")
    let a = SpatialRenderer.response(0.2,dt:1.0/60)
    let b = SpatialRenderer.response(0.2,dt:1.0/30)
    try expect(abs((1-a)*(1-a)-(1-b))<1e-6, "time-dependent interpolation")
    try expect(SpatialRenderer.motionResponse(0.2, angularError:0.1) == 0.2, "stationary jitter")
    try expect(SpatialRenderer.motionResponse(0.2, angularError:7) == 0.65, "moving head lag")
    try expect(SpatialRenderer.motionResponse(0, angularError:50) == 0, "freeze")
    var reset = SpatialSettings.adaptiveReference
    reset.next.midSend = 0.1
    reset.sideAzimuthDeg = 55
    reset.trackingEnabled = true
    let defaults = reset.restoringModeDefaults()
    try expect(defaults.sideAzimuthDeg == 30 && defaults.next.midSend == 0.7 && defaults.trackingEnabled, "adaptive reset")
    print("PASS  continuous landmark ramp, motion-adaptive smoothing, factory defaults, 30/60 Hz response")
    try expect(StereoCovariance(ll:1,rr:1,crossReal:1).centerWeight==1, "center")
    try expect(StereoCovariance(ll:1,rr:0).centerWeight==0, "hard pan")
    try expect(StereoCovariance(ll:1,rr:1,crossReal:-1).centerWeight==0, "inverted")
    try expect(StereoCovariance(ll:1,rr:1).centerWeight==0, "uncorrelated")
    let mirrorError = try diffuseMirrorProbe()
    print("DIFFUSE  relative mirror residual \(mirrorError)")
    try expect(mirrorError < 1e-4, "diffusion changed the image under channel swap")
    let n = 48000
    let v = (0..<n).map { Float(0.2 * sin(2 * Double.pi * 723 * Double($0)/48000)) }
    var seed: UInt64 = 7
    func noise() -> Float {
        seed = seed &* 6364136223846793005 &+ 1
        return Float(Int32(truncatingIfNeeded:seed>>32))/Float(Int32.max)
    }
    let left = v.map { $0 + 0.095*noise() }
    let right = v.map { $0 + 0.017*noise() }
    func run(_ l:[Float], _ r:[Float], _ method:PrimaryAmbientAlgorithm, _ protect:Bool, _ refine:Bool) throws -> [[Float]] {
        let buf = try PolyphaseResampler.makeBuffer(samples:[l.map(Double.init),r.map(Double.init)],sampleRate:48000)
        var cfg = SpatialPrepConfig(settings:.adaptiveReference)
        cfg.stabilizeCenter = protect
        cfg.primaryAmbientAlgorithm = method
        cfg.refine = refine
        let result = try require(SpatialPreprocessor.process(stereo:buf,config:cfg),"adaptive result")
        let y = result.stereoBuffer!.floatChannelData!
        let front = result.buffers.map { Array(UnsafeBufferPointer(start:$0.floatChannelData![0],count:n)) }
        var maxError: Float = 0
        for i in 0..<n {
            maxError = max(maxError,abs(front[0][i]+y[0][i]-l[i]),abs(front[1][i]+y[1][i]-r[i]))
        }
        try expect(maxError<1e-6,"reconstruction")
        return front
    }
    func projection(_ pair:[[Float]]) -> Double {
        var l = 0.0, r = 0.0
        for i in 6000..<(n-2000) {
            l += Double(pair[0][i] * v[i]); r += Double(pair[1][i] * v[i])
        }
        return 20*log10(abs(l/r))
    }
    for method in PrimaryAmbientAlgorithm.allCases {
        for refine in [false,true] where !refine || method == .covarianceModel {
            let before = try run(left,right,method,false,refine)
            let after = try run(left,right,method,true,refine)
            let swapped = try run(right,left,method,true,refine)
            let mono = try run(v,v,method,true,refine)
            let bias = projection(mono)
            let mirror = abs(projection(swapped)+projection(after))
            print(String(format:"CENTER  %@ refine=%d mono=%.6f dB mirror=%.6f dB, shared tone before %.4f after %.4f",
                         method.rawValue,refine ? 1 : 0,bias,mirror,projection(before),projection(after)))
            try expect(abs(bias)<0.005 && mirror<0.01,"mono or mirror bias")
        }
    }
}


func diffuseMirrorProbe() throws -> Double {
    let n = 48000
    var seed: UInt64 = 86
    func noise() -> Double {
        seed = seed &* 6364136223846793005 &+ 1
        return Double(Int32(truncatingIfNeeded:seed>>32))/Double(Int32.max)
    }
    let a = (0..<n).map { i in 0.2*sin(2 * Double.pi*723*Double(i)/48000) + 0.08*noise() }
    let b = (0..<n).map { i in 0.2*sin(2 * Double.pi*723*Double(i)/48000) + 0.08*noise() }
    func render(_ channels: [[Double]]) throws -> SpatialChannels {
        let input = try PolyphaseResampler.makeBuffer(samples:channels,sampleRate:48000)
        var config = SpatialPrepConfig(settings:.adaptiveReference)
        config.ambient = .diffuse
        config.refine = true
        config.adaptiveAmbientBlend = 0.7
        config.understand = true
        let guide = MusicGuidance(vocal:[.init(0,1),.init(2,1)])
        guard let result = SpatialPreprocessor.process(stereo:input,config:config,music:guide),
              result.routed.count == 4 else { throw AudioPipelineError.invalidSource }
        return result
    }
    let normal = try render([a,b])
    let mirror = try render([b,a])
    var power = 0.0, delta = 0.0
    for c in 0..<4 {
        let original = normal.routed[c].floatChannelData![0]
        let reversed = mirror.routed[c^1].floatChannelData![0]
        for i in 0..<n {
            let dx = Double(original[i] - reversed[i])
            power += Double(original[i])*Double(original[i])
            delta += dx*dx
        }
    }
    guard power > 0 else { throw AudioPipelineError.invalidSource }
    return sqrt(delta/power)
}
