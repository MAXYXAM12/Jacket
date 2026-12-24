import Foundation
import JacketCore

private struct ModelResult {
    let l:[Float], r:[Float], al:[Float], ar:[Float]
}

private func modelSeparate(_ l:[Float], _ r:[Float], algorithm:PrimaryAmbientAlgorithm,
                           learning:Double = 0.9, image:Double = 0.35, shrink:Double = 0.65) throws -> ModelResult {
    var pl = [Float](repeating:0,count:l.count), pr = pl, al = pl, ar = pl
    let result = l.withUnsafeBufferPointer { lp in
        r.withUnsafeBufferPointer { rp in
            pl.withUnsafeMutableBufferPointer { pp in
                pr.withUnsafeMutableBufferPointer { qp in
                    al.withUnsafeMutableBufferPointer { ap in
                        ar.withUnsafeMutableBufferPointer { bp in
                            switch algorithm {
                            case .classic:
                                return PrimaryAmbientProcessor(sampleRate:48_000)!.process(
                                    left:lp.baseAddress!,right:rp.baseAddress!,primaryLeft:pp.baseAddress!,primaryRight:qp.baseAddress!,
                                    ambientLeft:ap.baseAddress!,ambientRight:bp.baseAddress!,frameCount:l.count)
                            case .enhanced:
                                return EnhancedPrimaryAmbientProcessor(sampleRate:48_000,transientProtection:0,bassProtection:0)!.process(
                                    left:lp.baseAddress!,right:rp.baseAddress!,primaryLeft:pp.baseAddress!,primaryRight:qp.baseAddress!,
                                    ambientLeft:ap.baseAddress!,ambientRight:bp.baseAddress!,frameCount:l.count)
                            case .covarianceModel:
                                return ModelPrimaryAmbientProcessor(sampleRate:48_000,transientProtection:0,bassProtection:0,
                                    ambientLearning:learning,imagePreservation:image,statisticalShrinkage:shrink)!.process(
                                    left:lp.baseAddress!,right:rp.baseAddress!,primaryLeft:pp.baseAddress!,primaryRight:qp.baseAddress!,
                                    ambientLeft:ap.baseAddress!,ambientRight:bp.baseAddress!,frameCount:l.count)
                            }
                        }
                    }
                }
            }
        }
    }
    try expect(result,"Model PA processing failed")
    for i in l.indices {
        try expect(pl[i].isFinite && pr[i].isFinite && al[i].isFinite && ar[i].isFinite
              && abs(pl[i]+al[i]-l[i]) < 1e-6 && abs(pr[i]+ar[i]-r[i]) < 1e-6,"Model PA reconstruction failed")
    }
    return ModelResult(l:pl,r:pr,al:al,ar:ar)
}
private func power(_ l:[Float],_ r:[Float],_ range:Range<Int>) -> Double {
    range.reduce(0.0) { sum,i in sum+Double(l[i])*Double(l[i])+Double(r[i])*Double(r[i]) }
}
private func mse(_ r:ModelResult,_ l:[Float],_ rr:[Float],_ range:Range<Int>) -> Double {
    range.reduce(0.0) { sum,i in
        let el = Double(r.l[i]-l[i]), er = Double(r.r[i]-rr[i])
        return sum+el*el+er*er
    }/max(1e-30,power(l,rr,range))
}

func checkPrimaryAmbientModel() throws {
    // Analytic oracle: C = P + lambda B, P rank one, B genuinely complex
    // with unequal channel powers. G C must equal P, not just reconstruct X.
    let b = StereoCovariance(ll:1.55,rr:0.45,crossReal:0.12,crossImag:0.10)
    let pa = 0.64, pb = 0.36, pc = 0.8*0.6*cos(0.8), pd = -0.8*0.6*sin(0.8)
    let v = 0.31
    let c = StereoCovariance(ll:pa+v*b.ll,rr:pb+v*b.rr,
                            crossReal:pc+v*b.crossReal,crossImag:pd+v*b.crossImag)
    let f = PrimaryAmbientCovarianceFilter(mixture:c,ambient:b)
    try expect(abs(f.ambientAmount-2*v/c.trace)<1e-10,"广义特征值恢复环境能量失败")
    let col1 = f.apply(lr:c.ll,li:0,rr:c.crossReal,ri:-c.crossImag)
    let col2 = f.apply(lr:c.crossReal,li:c.crossImag,rr:c.rr,ri:0)
    try expect(abs(col1.0-pa)<1e-10 && abs(col1.1)<1e-10 && abs(col1.2-pc)<1e-10 && abs(col1.3+pd)<1e-10
        && abs(col2.0-pc)<1e-10 && abs(col2.1-pd)<1e-10 && abs(col2.2-pb)<1e-10 && abs(col2.3)<1e-10,
        "Matrix Wiener G*C must equal P")
    let scalar = PrimaryAmbientCovarianceFilter(mixture:c,ambient:b,imagePreservation:1)
    let g = 1-scalar.ambientAmount
    let z = scalar.apply(lr:0.2,li:0.3,rr:-0.5,ri:0.1)
    try expect(abs(z.0-g*0.2)<1e-12 && abs(z.1-g*0.3)<1e-12 && abs(z.2+g*0.5)<1e-12 && abs(z.3-g*0.1)<1e-12,
        "共享掩膜未保持复声道比例")
    let rank = PrimaryAmbientCovarianceFilter(mixture:.init(ll:pa,rr:pb,crossReal:pc,crossImag:pd),ambient:b)
    let out = rank.apply(lr:0.8,li:0,rr:0.6*cos(0.8),ri:0.6*sin(0.8))
    try expect(abs(out.0-0.8)<1e-10 && abs(out.1)<1e-10 && abs(out.2-0.6*cos(0.8))<1e-10 && abs(out.3-0.6*sin(0.8))<1e-10,
        "秩一复方向必须保留")
    let diffuse = PrimaryAmbientCovarianceFilter(mixture:b,ambient:b)
    try expect(abs(diffuse.ambientAmount-1)<1e-8,"已知全环境协方差应全部判为环境")
    try expect(rank.foregroundConfidence(effectiveSamples:4,strength:1)>0.999999, "rank-one confidence")
    try expect(diffuse.foregroundConfidence(effectiveSamples:4,strength:1)<1e-10, "diffuse confidence")
    print("PASS  PA Model: generalized eigenvalue, complex Wiener covariance identity, scalar ratio, rank-one")

    // Four seconds of known sources: first 1.5s only independent unequal
    // ambient, then a coherent panned foreground source mixed in.
    let n = 192_000
    var state:UInt64 = 0xdeab1234fed54321
    func noise()->Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Double(state>>32)/4294967296.0*2-1)
    }
    let nl = (0..<n).map{_ in noise()*0.24}, nr = (0..<n).map{_ in noise()*0.12}
    let start = 72_000
    let pl = (0..<n).map { i in i < start ? Float(0) : noise()*0.32 }
    let pr = pl.map { $0*0.68 }
    let l = (0..<n).map { pl[$0]+nl[$0] }, r = (0..<n).map { pr[$0]+nr[$0] }
    let foreground = (start+9600)..<(n-9600), background = 9600..<(start-9600)
    let classic = try modelSeparate(l,r,algorithm:.classic)
    let enhanced = try modelSeparate(l,r,algorithm:.enhanced)
    let isotropic = try modelSeparate(l,r,algorithm:.covarianceModel,learning:0,image:0,shrink:0)
    let learned = try modelSeparate(l,r,algorithm:.covarianceModel,learning:1,image:0,shrink:0)
    let hybrid = try modelSeparate(l,r,algorithm:.covarianceModel,shrink:0)
    let actual = try modelSeparate(l,r,algorithm:.covarianceModel)
    for (name,result) in [("classic",classic),("enhanced",enhanced),("isotropic MWF",isotropic),("learned MWF",learned),("hybrid no shrink",hybrid),("statistical hybrid",actual)] {
        let leakage = power(result.l,result.r,background)/power(l,r,background)
        print(String(format:"PA Model synthetic %@: primary NMSE %.5f, background primary leakage %.5f",name,mse(result,pl,pr,foreground),leakage))
    }
    try expect(power(learned.l,learned.r,background) < power(isotropic.l,isotropic.r,background),
               "学习不等能量环境模型应减少环境误分配")
    try expect(power(actual.l,actual.r,background) < power(hybrid.l,hybrid.r,background),
               "统计偏差修正必须减少已知纯环境片段的虚假前景")
    // Deliberately ambiguous: two overlapping independent dry sources.
    // Do not pretend there is a unique estimate; report the failure mode.
    let al = Array(nl.prefix(48_000)), ar = Array(nr.prefix(48_000))
    let ambiguous = try modelSeparate(al,ar,algorithm:.covarianceModel)
    let ambRange = 8192..<40_000
    print(String(format:"PA Model ambiguity: two independent dry hard-pan signals indistinguishable from diffuse noise, residual/input %.5f",
                 power(ambiguous.al,ambiguous.ar,ambRange)/power(al,ar,ambRange)))
    var s = SpatialSettings(); s.enabled = true; s.layout = .adaptive; s.primaryAmbientAlgorithm = .covarianceModel
    var change = s; change.primaryAmbientLearning = 0
    try expect(change.requiresPreparation(comparedTo:s),"learning change must reprepare")
    change = s; change.primaryImagePreservation = 1
    try expect(change.requiresPreparation(comparedTo:s),"image preservation change must reprepare")
    change = s; change.primaryImbalanceConstraint = 0
    try expect(!change.requiresPreparation(comparedTo:s),"legacy imbalance should not reprepare model")
    print("PASS  PA Model: learned ambient prior, comparison, mixture reconstruction, active config")
}

/// Comparison grid, separate from normal regression checks. Each condition
/// shares the same known source/ambient realizations between estimators.
func benchmarkPrimaryAmbientModel() throws {
    let n = 120_000, start = 48_000
    var state:UInt64 = 0x9922ac7dc312fed
    func random() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Double(state>>32)/4294967296.0*2-1)
    }
    let direct = (0..<n).map { i in i<start ? Float(0) : random() }
    let ambientL = (0..<n).map { _ in random() }, ambientR = (0..<n).map { _ in random() }
    let bg = 9600..<(start-9600), fg = (start+9600)..<(n-9600)
    let algorithms:[PrimaryAmbientAlgorithm] = [.classic,.enhanced,.covarianceModel]
    var sums = [Double](repeating:0,count:3), leaks = sums
    var winsMSE = 0, winsLeak = 0, winsBoth = 0, cases = 0
    print("PA benchmark: pan_deg,ambient_ild_db,PAR_db,classic_NMSE,enhanced_NMSE,model_NMSE,classic_leak,enhanced_leak,model_leak")
    for pan in [15.0,45.0,75.0] {
        let angle = pan*Double.pi/180
        for ild in [-6.0,0.0,6.0] {
            let ratio = pow(10,ild/10)
            let nL = Float(0.25*sqrt(ratio/(1+ratio))), nR = Float(0.25*sqrt(1/(1+ratio)))
            for par in [-3.0,6.0] {
                let scale = 0.25*pow(10,par/20)
                let dl = Float(scale*cos(angle)), dr = Float(scale*sin(angle))
                let pl = direct.map { $0*dl }, pr = direct.map { $0*dr }
                let l = (0..<n).map { pl[$0]+ambientL[$0]*nL }
                let r = (0..<n).map { pr[$0]+ambientR[$0]*nR }
                var errors:[Double] = [], leakage:[Double] = []
                for (i,method) in algorithms.enumerated() {
                    let result = try modelSeparate(l,r,algorithm:method)
                    let err = mse(result,pl,pr,fg)
                    let leak = power(result.l,result.r,bg)/power(l,r,bg)
                    errors.append(err); leakage.append(leak)
                    sums[i] += err; leaks[i] += leak
                }
                let bestMSE = errors[2] < min(errors[0],errors[1])
                let bestLeak = leakage[2] < min(leakage[0],leakage[1])
                if bestMSE { winsMSE += 1 }
                if bestLeak { winsLeak += 1 }
                if bestMSE && bestLeak { winsBoth += 1 }
                cases += 1
                print(String(format:"%.0f,%.0f,%.0f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f",
                             pan,ild,par,errors[0],errors[1],errors[2],leakage[0],leakage[1],leakage[2]))
            }
        }
    }
    for (i,algorithm) in algorithms.enumerated() {
        print(String(format:"PA grid %@: mean NMSE %.5f, mean background leakage %.5f",algorithm.rawValue,sums[i]/Double(cases),leaks[i]/Double(cases)))
    }
    print("PA grid model beats both: NMSE \(winsMSE)/\(cases), leakage \(winsLeak)/\(cases), both \(winsBoth)/\(cases)")
}
