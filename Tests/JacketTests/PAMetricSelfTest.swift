import Foundation
import JacketCore

func stereoNMSE(_ estL: [Double], _ estR: [Double], _ trueL: [Double], _ trueR: [Double]) -> Double {
    var err = 0.0, ref = 0.0
    for i in 0..<estL.count {
        let dl = estL[i] - trueL[i], dr = estR[i] - trueR[i]
        err += dl*dl + dr*dr
        ref += trueL[i]*trueL[i] + trueR[i]*trueR[i]
    }
    return err/max(1e-30, ref)
}

/// Exact metric identities. Benchmarks must call this first and abort on failure.
func checkPAMetricSelfTest() throws {
    let n = 20000
    var st: UInt64 = 0x7E57_2026
    func rnd() -> Double {
        st = st &* 6364136223846793005 &+ 1442695040888963407
        return Double((st >> 11) & ((1 << 53) - 1))/Double(1 << 53)*2 - 1
    }
    // Non-orthogonal ground-truth dry & ambient (correlation ~0.45) so Gram role bugs surface.
    let pL = (0..<n).map { 0.5*sin(Double($0)*0.071) + 0.2*rnd() }
    let pR = (0..<n).map { 0.4*sin(Double($0)*0.071 + 0.2) + 0.16*rnd() }
    let aL = (0..<n).map { 0.45*pL[$0] + 0.8*rnd() }
    let aR = (0..<n).map { 0.45*pR[$0] + 0.8*rnd() }
    // Orthogonalize residuals rP, rA onto complement of span(pL+pR, aL+aR) using Gram solve.
    let pCat = pL + pR, aCat = aL + aR
    func dot(_ x: [Double], _ y: [Double]) -> Double { var s = 0.0; for i in x.indices { s += x[i]*y[i] }; return s }
    let g11 = dot(pCat, pCat), g12 = dot(pCat, aCat), g22 = dot(aCat, aCat)
    let det = g11*g22 - g12*g12
    // Construct stereo residuals orthogonalized against span(pCat, aCat):
    func orthStereo(_ seedL: [Double], _ seedR: [Double]) -> ([Double], [Double]) {
        let c = seedL + seedR, b1 = dot(c, pCat), b2 = dot(c, aCat)
        let u = (g22*b1 - g12*b2)/det, b = (g11*b2 - g12*b1)/det
        let r = (0..<2*n).map { c[$0] - u*pCat[$0] - b*aCat[$0] }
        return (Array(r.prefix(n)), Array(r.suffix(n)))
    }
    let (rpL, rpR) = orthStereo((0..<n).map { _ in rnd() }, (0..<n).map { _ in rnd() })
    let (raL, raR) = orthStereo((0..<n).map { _ in rnd() }, (0..<n).map { _ in rnd() })
    let u0 = 1.15, b0 = 0.28, scaleR = 0.25
    // Scale residual energy to scaleR² * targetE.
    let resPNorm2 = dot(rpL+rpR, rpL+rpR)
    let kR = sqrt(scaleR*scaleR*(u0*u0*g11)/resPNorm2)
    let pHatL = (0..<n).map { u0*pL[$0] + b0*aL[$0] + kR*rpL[$0] }
    let pHatR = (0..<n).map { u0*pR[$0] + b0*aR[$0] + kR*rpR[$0] }
    let aU = 0.92, aB = 0.12, aScaleR = 0.18
    let raCat = raL + raR
    let kRA = sqrt(aScaleR*aScaleR*(aU*aU*g22)/dot(raCat, raCat))
    let aHatL = (0..<n).map { aU*aL[$0] + aB*pL[$0] + kRA*raL[$0] }
    let aHatR = (0..<n).map { aU*aR[$0] + aB*pR[$0] + kRA*raR[$0] }

    let rep = try require(PrimaryAmbientErrorDecomposition.measure(
        pTrueL: pL, pTrueR: pR, aTrueL: aL, aTrueR: aR,
        pHatL: pHatL, pHatR: pHatR, aHatL: aHatL, aHatR: aHatR), "nil report")
    try expect(abs(rep.primaryTargetProjectionGain - u0) < 1e-9, "u not exact: \(rep.primaryTargetProjectionGain)")
    try expect(abs(rep.primaryAmbientLeakProjectionGain - b0) < 1e-9, "beta not exact: \(rep.primaryAmbientLeakProjectionGain)")
    let expLSR = b0*b0*g22/(u0*u0*g11)
    let expDSR = scaleR*scaleR
    let expLSR_PA = aB*aB*g11/(aU*aU*g22)
    let expISR_A = aScaleR*aScaleR
    try expect(abs(rep.lsrAmbientIntoPrimaryRatio - expLSR)/expLSR < 1e-9, "LSR A->P mismatch")
    try expect(abs(rep.dsrDistortionRatio - expDSR)/expDSR < 1e-9, "DSR mismatch: \(rep.dsrDistortionRatio) vs \(expDSR)")
    try expect(abs(rep.lsrPrimaryIntoAmbientRatio - expLSR_PA)/expLSR_PA < 1e-9,
               "LSR P->A mismatch: \(rep.lsrPrimaryIntoAmbientRatio) vs \(expLSR_PA)")
    try expect(abs(rep.isrAmbientResidualRatio - expISR_A)/expISR_A < 1e-9, "ISR_A mismatch: \(rep.isrAmbientResidualRatio) vs \(expISR_A)")
    try expect(rep.closureRelativeError < 1e-12, "closure error \(rep.closureRelativeError)")

    // Identity exactness
    let id = try require(PrimaryAmbientErrorDecomposition.measure(
        pTrueL: pL, pTrueR: pR, aTrueL: aL, aTrueR: aR,
        pHatL: pL, pHatR: pR, aHatL: aL, aHatR: aR), "id nil")
    try expect(id.dsrDistortionRatio < 1e-24 && id.lsrAmbientIntoPrimaryRatio < 1e-24 &&
               id.lsrPrimaryIntoAmbientRatio < 1e-24 && id.isrAmbientResidualRatio < 1e-24,
               "identity not zero")

    // Swap routing must be penalized by BOTH LSR directions AND direct stem NMSE.
    let sw = try require(PrimaryAmbientErrorDecomposition.measure(
        pTrueL: pL, pTrueR: pR, aTrueL: aL, aTrueR: aR,
        pHatL: aL, pHatR: aR, aHatL: pL, aHatR: pR), "swap nil")
    let swapLSR_dB = 10*log10(sw.lsrAmbientIntoPrimaryRatio), swapLSRPA_dB = 10*log10(sw.lsrPrimaryIntoAmbientRatio)
    try expect(swapLSR_dB > 0 && swapLSRPA_dB > 0, "swap outputs not flagged as high leakage: \(swapLSR_dB), \(swapLSRPA_dB)")

    // Gaming anchors on mixture x = p + a:
    // Muted ambient (aHat=0) yields A-NMSE == 1.0 (0 dB SDR), proving direct NMSE cannot be gamed by muting a branch.
    let aNMSE_Muted = stereoNMSE([Double](repeating: 0, count: n), [Double](repeating: 0, count: n), aL, aR)
    try expect(abs(aNMSE_Muted - 1.0) < 1e-12, "muted ambient NMSE != 1.0")
    let pNMSE_Perfect = stereoNMSE(pL, pR, pL, pR)
    try expect(pNMSE_Perfect < 1e-28, "perfect NMSE != 0")
    print(String(format: "PASS Metric self-test: exact Gram recovery under correlation (u=%.4f β=%.4f), P→A & ISR denominators exact, swap LSR %.1f/%.1f dB, closure %.2e, muted-stem NMSE=%.1f",
                 rep.primaryTargetProjectionGain, rep.primaryAmbientLeakProjectionGain, swapLSR_dB, swapLSRPA_dB, rep.closureRelativeError, aNMSE_Muted))
}
