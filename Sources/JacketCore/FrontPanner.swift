import AVFoundation

/// Order: outer L/R, centre, inner L/R. Estimate direction from smoothed
/// second moments. A linear mid projection avoids rectifying individual samples.
struct FrontPanner {
    private var power = SIMD3<Double>.zero
    private var weights = SIMD3<Double>.zero
    private var leftColumn = SIMD8<Double>.zero, rightColumn = SIMD8<Double>.zero
    private let parametricScene: Bool
    private let detector, slew: Double
    init(rate: Double, parametricScene: Bool = false) {
        self.parametricScene = parametricScene
        detector = -expm1(-1 / (rate * 0.025))
        slew = -expm1(-1 / (rate * 0.012))
        // Bus order: [outerL, outerR, center, innerL, innerR]; start at outer L/R
        // identity so startup does not fade in from silence.
        leftColumn[0] = 1
        rightColumn[1] = 1
    }
    mutating func apply(_ planes: [AVAudioPCMBuffer], _ range: Range<Int>, cancelled: ()->Bool) -> Bool {
        guard planes.count == 5 else { return true }
        let p = planes.compactMap { $0.floatChannelData?[0] }
        guard p.count == 5, planes.allSatisfy({ range.upperBound <= Int($0.frameLength) }) else { return false }
        if parametricScene {
            for i in range {
                if i % 4096 == 0 && cancelled() { return false }
                let l = Double(p[0][i]), r = Double(p[1][i])
                power += detector * (SIMD3(l*l, r*r, l*r) - power)
                let a = sqrt(power.x), b = sqrt(power.y)
                let sum = a+b+1e-15
                let pan = (b-a)/sum
                let rho = min(1, max(0, power.z/(a*b+1e-15)))
                let (tl, tr) = ParametricSpatial.frontColumns(pan: pan, confidence: rho)
                leftColumn += (tl - leftColumn) * slew
                rightColumn += (tr - rightColumn) * slew
                let mix = leftColumn*l + rightColumn*r
                for row in 0..<5 { p[row][i] = Float(mix[row]) }
            }
            return true
        }
        for i in range {
            if i % 4096 == 0 && cancelled() { return false }
            let l = Double(p[0][i]), r = Double(p[1][i])
            power += detector * (SIMD3(l*l,r*r,l*r) - power)
            let a = sqrt(power.x), b = sqrt(power.y)
            let sum = a+b+1e-15
            let pan = (b-a)/sum
            let rho = min(1,max(0,power.z/(a*b+1e-15)))
            let allocation = FiveDirectionPrimary.allocate(SIMD2(a/sum,b/sum),pan:pan,confidence:rho)
            let target = SIMD3(allocation.leftMid,allocation.center,allocation.rightMid)
            weights += slew * (target-weights)
            let v = weights * (l+r)
            p[0][i] = Float(l - 0.75*v.x - 0.5*v.y - 0.25*v.z)
            p[1][i] = Float(r - 0.25*v.x - 0.5*v.y - 0.75*v.z)
            p[2][i] = Float(v.y)
            p[3][i] = Float(v.x)
            p[4][i] = Float(v.z)
        }
        return true
    }
}
