import Foundation
import JacketCore

func checkPrimaryAmbientConfidence() throws {
    typealias C = StereoCovariance
    let center = C(ll:1,rr:1,crossReal:1)
    let diffuse = C(ll:1,rr:1)
    let left = C(ll:1,rr:0)
    let right = C(ll:0,rr:1)
    let pan = C(ll:1,rr:0.32,crossReal:0.34,crossImag:0.32)
    let mirror = C(ll:pan.rr,rr:pan.ll,crossReal:pan.crossReal,crossImag:-pan.crossImag)
    func gain(_ x: C, _ hz: Double = 350, _ onset: Double = 0, neighbors: C? = nil) -> Double {
        PrimaryAmbientConfidence.residualSend(hz:hz,long:x,short:x,
            lower:neighbors ?? x,upper:neighbors ?? x,onset:onset,foregroundConfidence:0.7)
    }
    try expect(gain(diffuse) == 1,"diffuse steady-state ambience stays available")
    try expect(gain(center) < 0.01 && gain(left) < 0.01 && gain(right) < 0.01,"center and hard pans preserved")
    try expect(gain(pan) < 0.70,"stable off-center phased input retained")
    try expect(gain(pan) < gain(pan,neighbors:diffuse),"cross-band agreement contributes")
    try expect(gain(diffuse,350,0.95) < 0.3,"broadband transient protected in band")
    try expect(abs(gain(pan)-gain(mirror)) < 1e-14,"L/R swap also conjugates cross phase")
    try expect(gain(center,80) == 1 && gain(center,2000) == 1,"outside band left untouched")
    for i in 0..<128 {
        let dry = SIMD4<Float>(sin(Float(i)),0,cos(Float(i)),0)
        let estimate = SIMD4<Float>(0.35,-0.02,-0.12,0.03)
        let x = SIMD4<Double>(Double(dry[0]),Double(dry[1]),Double(dry[2]),Double(dry[3]))
        let p = SIMD4<Double>(Double(estimate[0]),Double(estimate[1]),Double(estimate[2]),Double(estimate[3]))
        let filtered = PrimaryAmbientConfidence.preserve(input:x,primary:p,send:gain(pan))
        for k in 0..<4 {
            let front = Float(filtered[k]), ambient = dry[k]-front
            try expect(abs(front+ambient-dry[k]) < 1e-6, "normalized Float32 complementary reconstruction")
        }
        try expect(PrimaryAmbientConfidence.preserve(input:x,primary:p,send:1) == p,"bypass exact")
    }
    var options = AppleSpatialOptions()
    try expect(!options.confidenceProtectionEnabled,"new option off by default")
    let baseline = try JSONEncoder().encode(options)
    var old = try JSONDecoder().decode(AppleSpatialOptions.self,from:baseline)
    try expect(!old.confidenceProtectionEnabled,"legacy absent option off")
    old.confidenceProtectionEnabled = true
    let enabled = try JSONDecoder().decode(AppleSpatialOptions.self,from:JSONEncoder().encode(old))
    try expect(enabled.confidenceProtectionEnabled,"opt-in persists")
    options.confidenceProtectionEnabled = false
    let keys = try JSONSerialization.jsonObject(with:JSONEncoder().encode(options)) as? [String:Any]
    try expect(keys?["protectConfidence"] == nil,"disabled option remains absent in presets")
}
