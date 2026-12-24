import Foundation
import JacketCore

private struct PAResult {
    var l: [Float]
    var r: [Float]
    var al: [Float]
    var ar: [Float]
}

private func separate(_ l: [Float], _ r: [Float], rate: Double,
                      classic: Bool = false, transient: Double = 0, bass: Double = 0,
                      cancel: () -> Bool = { false }) throws -> PAResult {
    let count = l.count
    var pl = [Float](repeating: 0, count: count), pr = pl, al = pl, ar = pl
    let completed = l.withUnsafeBufferPointer { left in
        r.withUnsafeBufferPointer { right in
            pl.withUnsafeMutableBufferPointer { primaryLeft in
                pr.withUnsafeMutableBufferPointer { primaryRight in
                    al.withUnsafeMutableBufferPointer { ambientLeft in
                        ar.withUnsafeMutableBufferPointer { ambientRight in
                            if classic {
                                return PrimaryAmbientProcessor(sampleRate: rate)!.process(
                                    left: left.baseAddress!, right: right.baseAddress!,
                                    primaryLeft: primaryLeft.baseAddress!, primaryRight: primaryRight.baseAddress!,
                                    ambientLeft: ambientLeft.baseAddress!, ambientRight: ambientRight.baseAddress!,
                                    frameCount: count, isCancelled: cancel)
                            }
                            return EnhancedPrimaryAmbientProcessor(sampleRate: rate,
                                transientProtection: transient, bassProtection: bass)!.process(
                                    left: left.baseAddress!, right: right.baseAddress!,
                                    primaryLeft: primaryLeft.baseAddress!, primaryRight: primaryRight.baseAddress!,
                                    ambientLeft: ambientLeft.baseAddress!, ambientRight: ambientRight.baseAddress!,
                                    frameCount: count, isCancelled: cancel)
                        }
                    }
                }
            }
        }
    }
    try expect(completed, "PA Lab 被取消")
    return PAResult(l: pl, r: pr, al: al, ar: ar)
}

private func energy(_ left: [Float], _ right: [Float], range: Range<Int>) -> Double {
    range.reduce(0.0) { total, i in
        total + Double(left[i])*Double(left[i]) + Double(right[i])*Double(right[i])
    }
}

private func residualFraction(_ result: PAResult, _ l: [Float], _ r: [Float], _ range: Range<Int>) -> Double {
    energy(result.al, result.ar, range: range) / max(1e-30,energy(l,r,range:range))
}

private func reconstruction(_ result: PAResult, _ l: [Float], _ r: [Float]) throws {
    var maxError: Float = 0
    for i in l.indices {
        try expect(result.l[i].isFinite && result.r[i].isFinite && result.al[i].isFinite && result.ar[i].isFinite,
                   "增强分解产生非有限值")
        maxError = max(maxError, abs(result.l[i]+result.al[i]-l[i]), abs(result.r[i]+result.ar[i]-r[i]))
    }
    try expect(maxError < 1e-6, "增强分解不能重建原信号：\(maxError)")
}

func checkPrimaryAmbientLab() throws {
    let rate = 48_000.0
    let n = 48_000
    let region = 8192..<(n-8192)
    let l = (0..<n).map { Float(0.23*sin(2*Double.pi*507*Double($0)/rate) + 0.17*sin(2*Double.pi*2231*Double($0)/rate)) }
    let silent = [Float](repeating: 0,count:n)
    for pair in [(l,l),(l,l.map{-0.7*$0}),(l,silent),(silent,l)] {
        let result = try separate(pair.0,pair.1,rate:rate)
        try reconstruction(result,pair.0,pair.1)
        let fraction = residualFraction(result,pair.0,pair.1,region)
        try expect(fraction < 1e-8, "固定相干方向（含反相、极端声像）应保留：\(fraction)")
    }
    let zero = try separate(silent,silent,rate:rate,transient:1,bass:1)
    try reconstruction(zero,silent,silent)
    try expect(energy(zero.l,zero.r,range:0..<n) == 0, "静音必须保持静音")
    let short = try separate([0.4,-0.2,0.1],[-0.2,0.1,-0.05],rate:rate)
    try reconstruction(short,[0.4,-0.2,0.1],[-0.2,0.1,-0.05])
    for fs in [44_100.0,48_000,88_200,96_000,176_400,192_000,384_000] {
        let win = EnhancedPrimaryAmbientProcessor.analysisSize(sampleRate:fs)
        try expect(abs(Double(win)/fs - 2048/48000.0) < 0.005, "FFT 时长应随采样率保持：\(fs) / \(win)")
    }
    print("PASS  PA Lab: fixed time resolution, rank-one/hard-pan/anti-phase, silence, boundaries")

    // Deterministic independent channel noise with a 4:1 power imbalance.
    // This is a known ambiguous eigengap for the original method.
    var state: UInt64 = 0x123456789abcdef
    func noise() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Double(state >> 32)/4294967296.0*2-1)
    }
    let nl = (0..<n).map { _ in noise()*0.24 }
    let nr = (0..<n).map { _ in noise()*0.12 }
    let classic = try separate(nl,nr,rate:rate,classic:true)
    let advanced = try separate(nl,nr,rate:rate)
    try reconstruction(advanced,nl,nr)
    let oldFraction = residualFraction(classic,nl,nr,region)
    let newFraction = residualFraction(advanced,nl,nr,region)
    print(String(format:"PA Lab independent asymmetric noise residual energy/input: classic %.3f enhanced %.3f",oldFraction,newFraction))
    try expect(newFraction > oldFraction + 0.03, "不相关但能量不均衡的输入应保留更多环境成分")

    // Known coherent stereo source mixed with independent diffuse noise.
    // Compare the actual primary waveform with the injected source.
    let knownL = (0..<n).map { _ in noise()*0.32 }
    let knownR = knownL.map { $0*0.78 }
    let mixL = (0..<n).map { knownL[$0]+nl[$0]*0.45 }
    let mixR = (0..<n).map { knownR[$0]+nr[$0]*0.9 }
    let mixClassic = try separate(mixL,mixR,rate:rate,classic:true)
    let mixEnhanced = try separate(mixL,mixR,rate:rate)
    try reconstruction(mixEnhanced,mixL,mixR)
    func normalizedMSE(_ result: PAResult) -> Double {
        let err = region.reduce(0.0) { sum,i in
            let l = Double(result.l[i]-knownL[i]), r = Double(result.r[i]-knownR[i])
            return sum+l*l+r*r
        }
        return err/energy(knownL,knownR,range:region)
    }
    let mseClassic = normalizedMSE(mixClassic), mseEnhanced = normalizedMSE(mixEnhanced)
    print(String(format:"PA Lab known direct+diffuse normalized primary MSE: classic %.5f enhanced %.5f",mseClassic,mseEnhanced))
    try expect(mseEnhanced < mseClassic*1.05, "增强方法不能显著恶化已知相关直达声估计")

    // Two different low-frequency components, each with ambiguous stereo
    // evidence. Full protection is a blend to front sources, not L/R mono.
    let bl = (0..<n).map { Float(0.22*sin(2*Double.pi*43*Double($0)/rate)) }
    let br = (0..<n).map { Float(0.22*sin(2*Double.pi*59*Double($0)/rate)) }
    let bass0 = try separate(bl,br,rate:rate)
    let bass1 = try separate(bl,br,rate:rate,bass:1)
    try reconstruction(bass1,bl,br)
    let fraction0 = residualFraction(bass0,bl,br,region)
    let fraction1 = residualFraction(bass1,bl,br,region)
    print(String(format:"PA Lab low-frequency residual: unprotected %.5f protected %.5f",fraction0,fraction1))
    try expect(fraction1 < fraction0 * 0.25, "低频保留必须减少低频残余")
    // A short decorrelated noise burst against a diffuse background.
    var tl = nl.map{$0*0.07}, tr = nr.map{$0*0.14}
    let burstStart = 24_000, burstEnd = burstStart+100
    for i in burstStart..<burstEnd {
        tl[i] += noise()*0.55
        tr[i] += noise()*0.55
    }
    let t0 = try separate(tl,tr,rate:rate)
    let t1 = try separate(tl,tr,rate:rate,transient:1)
    try reconstruction(t1,tl,tr)
    let tOld = residualFraction(t0,tl,tr,burstStart..<burstEnd)
    let tNew = residualFraction(t1,tl,tr,burstStart..<burstEnd)
    print(String(format:"PA Lab onset residual: unprotected %.5f protected %.5f",tOld,tNew))
    try expect(tNew < tOld*0.9, "瞬态保留应减少突发信号的环境残余")

    // Check Classic/Enhanced and controls in prepared config, including bypass.
    var s = SpatialSettings(); s.enabled = true; s.layout = .adaptive
    var modified = s; modified.primaryAmbientAlgorithm = .classic
    try expect(modified.requiresPreparation(comparedTo:s), "切换分解算法应重新准备")
    var classicControls = modified; classicControls.primaryBassProtection = 0
    try expect(!classicControls.requiresPreparation(comparedTo:modified), "原版不应受增强参数影响")
    var bypass = s; bypass.adaptiveAmbientBlend = 0
    var changedBypass = bypass; changedBypass.primaryAmbientAlgorithm = .classic
    changedBypass.primaryTransientProtection = 0
    try expect(!changedBypass.requiresPreparation(comparedTo:bypass), "零分解时无需重新处理")
    let encoded = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SpatialSettings.self,from:encoded)
    try expect(decoded == s, "增强设置持久化失败")
    print("PASS  PA Lab: residual redistribution, bass and onset protection, configuration migration")
}
