import Foundation
import JacketCore

func checkDirectionalPAExperiments() throws {
    let c = SIMD3<Double>(0.55,0.45,0.27), identity = SIMD3<Double>(1,1,0)
    let x = DirectionalSendCovariance.calibrate(c,strength:0.8)
    let y = DirectionalSendCovariance.transformed(c,by:x)
    try expect(x != identity && abs(y[2]) < abs(c[2]),"useful covariance contraction")
    try expect(abs(y[0]-c[0]) < 0.01*c[0] && abs(y[1]-c[1]) < 0.01*c[1],"power budgets")
    try expect(y[0]*y[1] >= y[2]*y[2],"calibrated covariance remains PSD")
    try expect(DirectionalSendCovariance.calibrate(.init(1,1,1),strength:1) == identity,"rank-one fallback")
    try expect(DirectionalSendCovariance.calibrate(c,strength:0) == identity,"zero exact bypass")
    let xm = DirectionalSendCovariance.calibrate(.init(c[1],c[0],c[2]),strength:0.8)
    try expect(abs(xm[0]-x[1])+abs(xm[1]-x[0])+abs(xm[2]-x[2]) < 1e-12,"mirror covariance")
    for step in -128...128 {
        let pan = Double(step)/128
        let l = 0.3*(1-pan), r = 0.3*(1+pan)
        let mix = FiveDirectionPrimary.allocate(.init(l,r),pan:pan,confidence:0.8)
        let mirrored = FiveDirectionPrimary.allocate(.init(r,l),pan:-pan,confidence:0.8)
        try expect(abs(mix.stereo[0]-l)+abs(mix.stereo[1]-r)<1e-12,"five-direction exact fold")
        try expect(abs(mirrored.leftMid-mix.rightMid)+abs(mirrored.farLeft-mix.farRight)<1e-12,"five-direction mirror")
    }
    let no = FiveDirectionPrimary.allocate(.init(0.5,0.5),pan:0.1,confidence:0.1)
    try expect(no.leftMid == 0 && no.center == 0 && no.rightMid == 0,"uncertain pan fallback")
    let opposite = FiveDirectionPrimary.allocate(.init(-0.5,0.5),pan:0,confidence:1)
    try expect(opposite.center == 0 && opposite.stereo == .init(-0.5,0.5),"anti-phase fallback")
    var summary = PrimaryAmbientEvidenceSummary()
    summary.append(proposed:.init(1,0,2,0),send:0.5)
    try expect(summary.frames == 1 && summary.retention == 0.25,"debug retention reports energy")
}
