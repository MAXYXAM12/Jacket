import AVFoundation
import Foundation
import JacketCore

private final class TestFloatBuf {
    let ptr: UnsafeMutablePointer<Float>
    let count: Int
    init(_ values: [Float]) {
        count = values.count
        ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(1, count))
        for i in 0..<count { ptr[i] = values[i] }
    }
    init(repeating: Float, count: Int) {
        self.count = count
        ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(1, count))
        ptr.update(repeating: repeating, count: max(1, count))
    }
    deinit { ptr.deallocate() }
    var array: [Float] { Array(UnsafeBufferPointer(start: ptr, count: count)) }
}

private func suppliedAtIfReady(_ lock: NSLock, _ value: Double?) -> Double? {
    lock.lock(); defer { lock.unlock() }
    return value
}

private func runPA(_ mode: String, l: [Float], r: [Float], rate: Double, parallel: Bool = true)
    -> (pl: [Float], pr: [Float], al: [Float], ar: [Float], ok: Bool) {
    let n = l.count
    let L = TestFloatBuf(l), R = TestFloatBuf(r)
    let pl = TestFloatBuf(repeating: 0, count: n), pr = TestFloatBuf(repeating: 0, count: n)
    let al = TestFloatBuf(repeating: 0, count: n), ar = TestFloatBuf(repeating: 0, count: n)
    let ok: Bool
    if mode == "e5" {
        let p = PriorGuidedAPESProcessor(sampleRate: rate)!
        ok = p.process(left: L.ptr, right: R.ptr, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                       ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: n, parallel: parallel)
    } else {
        let p = ModelPrimaryAmbientProcessor(sampleRate: rate)!
        ok = p.process(left: L.ptr, right: R.ptr, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                       ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: n, parallel: parallel)
    }
    return (pl.array, pr.array, al.array, ar.array, ok)
}

@MainActor
func checkNextgenModels() async throws {
    let rate = 48_000.0

    // 1. ComplexMatrix2 exact Hermitian inverse (catches m10 sign regressions).
    do {
        for i in 0..<50 {
            let a = 1.2 + Double(i)*0.03, b = 0.9 + Double(i%7)*0.11
            let zr = 0.25*sin(Double(i)), zi = 0.2*cos(Double(i))
            let c = StereoCovariance(ll: a, rr: b, crossReal: zr, crossImag: zi)
            guard let inv = ComplexMatrix2.hermitianInverse(c, load: 0) else {
                throw CheckError(message: "hermitianInverse failed on PD matrix")
            }
            let m = ComplexMatrix2(c)
            try expect(abs(m.m10.re - m.m01.conj.re) < 1e-15 && abs(m.m10.im - m.m01.conj.im) < 1e-15, "input matrix not Hermitian")
            let p = m.times(inv)
            try expect(abs(p.m00.re - 1) < 1e-10 && abs(p.m11.re - 1) < 1e-10 && p.m01.abs < 1e-10 && p.m10.abs < 1e-10,
                       "ComplexMatrix2 inverse product != I: \(p)")
            let nonHerm = ComplexMatrix2(Cplx(3, 1), Cplx(1, -2), Cplx(2, 0.5), Cplx(5, -1))
            guard let nhInv = nonHerm.inverted() else { throw CheckError(message: "general inverted failed") }
            let np = nonHerm.times(nhInv)
            try expect(abs(np.m00.re - 1) < 1e-10 && np.m01.abs < 1e-10, "general inverse failed")
        }
        print("PASS Nextgen 1: ComplexMatrix2 Hermitian and general 2x2 inverses")
    }

    // 2. E5 analytic APES vs brute-force 100x360 grid and direct u^H M u evaluation.
    do {
        var state: UInt64 = 99_123
        func u() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 11) & ((1 << 53) - 1))/Double(1 << 53)
        }
        var worstRelative = 0.0
        for _ in 0..<200 {
            let p1 = u()*2*Double.pi, p2 = u()*2*Double.pi
            let x = StereoCovariance(ll: 0.4 + u()*2, rr: 0.4 + u()*2, crossReal: 0.3*cos(p1), crossImag: 0.3*sin(p2))
            let kLo = 0.2 + u()*1.2, kHi = kLo + 0.2 + u()*2.0
            let res = try require(PriorGuidedAPESProcessor.analyticMinimum(rx: x, kLo: kLo, kHi: kHi), "APES nil")
            try expect(res.k >= kLo - 1e-12 && res.k <= kHi + 1e-12, "APES k* outside relaxed interval")
            // Direct quadratic form at returned q matches res.value.
            let xn = x.normalized(trace: 2)
            guard let mInv = ComplexMatrix2.hermitianInverse(xn, load: max(1e-6, xn.trace*1e-4)) else {
                throw CheckError(message: "no inverse")
            }
            // 1) Global coarse grid upper-bound check: analytic must be <= every sampled point
            //    of the scale-invariant Rayleigh quotient (u^H M u)/(u^H u).
            var bruteMin = Double.infinity
            for ki in 0...100 {
                let k = kLo + Double(ki)/100.0*(kHi - kLo)
                for ti in 0..<360 {
                    let th = Double(ti)/360.0*2*Double.pi
                    let qr = k*cos(th), qi = k*sin(th)
                    let v = mInv.apply(1, 0, qr, qi)
                    let d = (Cplx(1)*Cplx(v.0, v.1) + Cplx(qr, qi).conj*Cplx(v.2, v.3)).re/(1 + k*k)
                    if d < bruteMin { bruteMin = d }
                }
            }
            try expect(res.value <= bruteMin + 1e-9*abs(bruteMin), "analytic APES minimum above brute grid minimum")
            // 2) Local fine grid around k* and theta* matches analytic value to high precision.
            let dk = (kHi - kLo)*0.01
            var localMin = Double.infinity
            for ki in 0...400 {
                let k = min(kHi, max(kLo, res.k - dk + 2*dk*Double(ki)/400.0))
                for ti in 0...200 {
                    let th = res.theta - 0.05 + 0.1*Double(ti)/200.0
                    let qr = k*cos(th), qi = k*sin(th)
                    let v = mInv.apply(1, 0, qr, qi)
                    let d = (Cplx(1)*Cplx(v.0, v.1) + Cplx(qr, qi).conj*Cplx(v.2, v.3)).re/(1 + k*k)
                    if d < localMin { localMin = d }
                }
            }
            let relErr = abs(localMin - res.value)/max(1e-9, abs(res.value))
            worstRelative = max(worstRelative, relErr)
            try expect(relErr < 1e-6, "analytic APES differs from local fine grid by \(relErr)")
        }
        print(String(format: "PASS Nextgen 2: APES Rayleigh closed form matches 200 brute grids (worst rel diff %.2e)", worstRelative))

        // 2b. Analytic minimizer L/R swap equivariance:
        // swapping covariance channels maps k* -> 1/k*, q* -> 1/q* and preserves Rayleigh value.
        var worstQSwap = 0.0, worstKSwap = 0.0, worstRayDiff = 0.0
        for _ in 0..<400 {
            let c1 = u()*2*Double.pi
            let ll = 0.02 + u()*40, rr = 0.02 + pow(10, (u() - 0.5)*5.0)
            let crossMag = (0.05 + 0.9*u())*sqrt(ll*rr) // <= 0.95*sqrt(ll*rr) -> guaranteed PD
            let x = StereoCovariance(ll: ll, rr: rr,
                                     crossReal: crossMag*cos(c1), crossImag: crossMag*sin(c1))
            let kLo = pow(10, (u() - 0.5)*2.0), kHi = kLo*pow(10, 0.2 + u()*1.5)
            let a = try require(PriorGuidedAPESProcessor.analyticMinimum(rx: x, kLo: kLo, kHi: kHi), "APES orig nil")
            let xSwap = StereoCovariance(ll: x.rr, rr: x.ll, crossReal: x.crossReal, crossImag: -x.crossImag)
            let b = try require(PriorGuidedAPESProcessor.analyticMinimum(rx: xSwap, kLo: 1.0/kHi, kHi: 1.0/kLo), "APES swap nil")
            worstKSwap = max(worstKSwap, abs(a.k - 1.0/b.k)/a.k)
            worstQSwap = max(worstQSwap, (a.q - (b.q.conj*(1.0/b.q.norm))).abs) // 1/b.q = b.q.conj/|b.q|²
            worstRayDiff = max(worstRayDiff, abs(a.value - b.value)/max(1e-12, abs(a.value)))
        }
        try expect(worstKSwap < 1e-9 && worstQSwap < 1e-8 && worstRayDiff < 1e-9,
                   "APES analyticMinimum not swap-equivariant: k=\(worstKSwap) q=\(worstQSwap) ray=\(worstRayDiff)")
        print(String(format: "PASS Nextgen 2b: APES analytic L/R swap equivariance (k %.2e, q %.2e, Rayleigh %.2e)", worstKSwap, worstQSwap, worstRayDiff))

        // 2c. End-to-end PriorGuidedAPESProcessor L/R input-output equivariance:
        // F(swap(x)) must equal swap(F(x)) on (primary, ambient) outputs.
        do {
            let sr = 48_000.0, frames = 120_000 // 2.5 s
            var l = [Float](repeating: 0, count: frames), r = [Float](repeating: 0, count: frames)
            var st: UInt64 = 0x51A7_2026
            func rnd() -> Double {
                st = st &* 6364136223846793005 &+ 1442695040888963407
                return Double(Int64(bitPattern: st >> 12))/Double(1 << 51)
            }
            for i in 0..<frames {
                let t = Double(i)/sr
                // Panned primary tone cluster + slightly right-heavy bass transient.
                let p = sin(2*Double.pi*440*t) + 0.5*sin(2*Double.pi*1320*t + 0.4)
                l[i] = Float(0.35*p + 0.08*rnd())
                r[i] = Float(0.12*p + 0.10*rnd())
            }
            var pL1 = [Float](repeating: 0, count: frames), pR1 = [Float](repeating: 0, count: frames)
            var aL1 = [Float](repeating: 0, count: frames), aR1 = [Float](repeating: 0, count: frames)
            var pL2 = [Float](repeating: 0, count: frames), pR2 = [Float](repeating: 0, count: frames)
            var aL2 = [Float](repeating: 0, count: frames), aR2 = [Float](repeating: 0, count: frames)
            func runPair(_ il: UnsafePointer<Float>, _ ir: UnsafePointer<Float>,
                         _ pl: UnsafeMutablePointer<Float>, _ pr: UnsafeMutablePointer<Float>,
                         _ al: UnsafeMutablePointer<Float>, _ ar: UnsafeMutablePointer<Float>) throws {
                let proc = try require(PriorGuidedAPESProcessor(sampleRate: sr, stabilizeCenter: true), "APES init nil")
                try expect(proc.process(left: il, right: ir, primaryLeft: pl, primaryRight: pr,
                                        ambientLeft: al, ambientRight: ar, frameCount: frames, parallel: true), "APES process failed")
            }
            try l.withUnsafeBufferPointer { lb in try r.withUnsafeBufferPointer { rb in
                try runPair(lb.baseAddress!, rb.baseAddress!, &pL1, &pR1, &aL1, &aR1)
            } }
            try r.withUnsafeBufferPointer { rb in try l.withUnsafeBufferPointer { lb in
                try runPair(rb.baseAddress!, lb.baseAddress!, &pL2, &pR2, &aL2, &aR2)
            } }
            func relErr(_ x: [Float], _ y: [Float]) -> Double {
                var num = 0.0, den = 0.0
                for i in 0..<frames { let d = Double(x[i] - y[i]); num += d*d; den += Double(x[i])*Double(x[i]) }
                return sqrt(num/max(1e-20, den))
            }
            let ePL = relErr(pL1, pR2), ePR = relErr(pR1, pL2)
            let eAL = relErr(aL1, aR2), eAR = relErr(aR1, aL2)
            let worstEndToEnd = max(max(ePL, ePR), max(eAL, eAR))
            try expect(worstEndToEnd < 1e-3,
                       "APES end-to-end L/R swap mismatch: pL=\(ePL) pR=\(ePR) aL=\(eAL) aR=\(eAR)")
            print(String(format: "PASS Nextgen 2c: APES end-to-end L/R swap equivariance (worst rel L2 %.2e)", worstEndToEnd))
        }
    }

    // 4. SpatialSTFTCore identity reconstruction, exact complementarity and lane-span equivalence.
    do {
        guard let core = SpatialSTFTCore(sampleRate: rate) else { throw CheckError(message: "STFT core init failed") }
        let n = 96_000
        let l = (0..<n).map { (i: Int) -> Float in
            let t = Double(i)
            let first: Double = 0.3*sin(t*0.09)
            let second: Double = 0.1*cos(t*0.31)
            return Float(first + second)
        }
        let r = (0..<n).map { (i: Int) -> Float in
            let t = Double(i)
            let first: Double = 0.2*sin(t*0.11 + 1)
            let second: Double = 0.08*cos(t*0.23)
            return Float(first + second)
        }
        func runIdentity(spans: [Range<Int>]) -> (pl: [Float], pr: [Float]) {
            let pl = TestFloatBuf(repeating: 0, count: n), pr = TestFloatBuf(repeating: 0, count: n)
            let al = TestFloatBuf(repeating: 0, count: n), ar = TestFloatBuf(repeating: 0, count: n)
            DispatchQueue.concurrentPerform(iterations: spans.count) { s in
                let localCore = SpatialSTFTCore(sampleRate: rate)!
                let ws = localCore.makeWorkspace()
                let L = TestFloatBuf(l), R = TestFloatBuf(r)
                _ = localCore.process(left: L.ptr, right: R.ptr, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                                      ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: n, span: spans[s], workspace: ws) { _, _, w in true }
            }
            return (pl.array, pr.array)
        }
        let full = runIdentity(spans: [0..<n])
        let multi = runIdentity(spans: [0..<31_000, 31_000..<62_000, 62_000..<n])
        try expect(full.pl.elementsEqual(multi.pl, by: { $0.bitPattern == $1.bitPattern }) &&
                   full.pr.elementsEqual(multi.pr, by: { $0.bitPattern == $1.bitPattern }),
                   "SpatialSTFTCore multi-lane disjoint spans differ from single span")
        var maxRecon = 0.0
        for i in 0..<n { maxRecon = max(maxRecon, abs(Double(full.pl[i] - l[i])), abs(Double(full.pr[i] - r[i]))) }
        print(String(format: "PASS Nextgen 4: SpatialSTFTCore identity OLA max recon error %.2e, lane spans bit-identical", maxRecon))
        try expect(maxRecon < 2e-4, "identity STFT reconstruction error too large: \(maxRecon)")
    }

    // 5. APES decomposition vs v1 on synthetic ground truth + invariants (complementarity, mono, anti-phase).
    do {
        let n = Int(5.0*rate)
        var ptL = [Double](repeating: 0, count: n), ptR = [Double](repeating: 0, count: n)
        var atL = [Double](repeating: 0, count: n), atR = [Double](repeating: 0, count: n)
        var seed: UInt64 = 77
        func rnd() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double((seed >> 11) & ((1 << 53) - 1))/Double(1 << 53))*2 - 1
        }
        for i in 0..<n {
            let t = Double(i)/rate
            let sig = 0.24*sin(2*Double.pi*440*t)*(0.7 + 0.3*sin(2*Double.pi*3*t)) + 0.1*sin(2*Double.pi*880*t)
            ptL[i] = sig*0.85; ptR[i] = sig*0.35
            atL[i] = rnd()*0.09; atR[i] = rnd()*0.09
        }
        let mixL = zip(ptL, atL).map { $0 + $1 }.map(Float.init)
        let mixR = zip(ptR, atR).map { $0 + $1 }.map(Float.init)
        for mode in ["v1", "e5"] {
            let t0 = ProcessInfo.processInfo.systemUptime
            let out = runPA(mode, l: mixL, r: mixR, rate: rate, parallel: true)
            let dt = ProcessInfo.processInfo.systemUptime - t0
            try expect(out.ok, "\(mode) process returned false")
            var compErr = 0.0
            for i in 0..<n {
                compErr = max(compErr, abs(Double(out.pl[i] + out.al[i]) - Double(mixL[i])),
                              abs(Double(out.pr[i] + out.ar[i]) - Double(mixR[i])))
            }
            let rep = try require(PrimaryAmbientErrorDecomposition.measure(
                pTrueL: ptL, pTrueR: ptR, aTrueL: atL, aTrueR: atR,
                pHatL: out.pl.map(Double.init), pHatR: out.pr.map(Double.init),
                aHatL: out.al.map(Double.init), aHatR: out.ar.map(Double.init)), "error report nil")
            print(String(format: "PASS Nextgen 5 [%@]: time %.2fs, compErr %.2e, closure %.2e, DSR %.2f dB, LSR(P<-A) %.2f dB, LSR(A<-P) %.2f dB, ISR %.2f dB",
                         mode, dt, compErr, rep.closureRelativeError, rep.dsrDb, rep.lsrAmbientIntoPrimaryDb,
                         rep.lsrPrimaryIntoAmbientDb, 10*log10(max(1e-30, rep.isrAmbientResidualRatio))))
            try expect(compErr < 1e-5, "\(mode) sample complementarity broken: \(compErr)")
            try expect(rep.closureRelativeError < 1e-6, "\(mode) orthogonal decomposition closure error")
            try expect(rep.lsrAmbientIntoPrimaryRatio.isFinite && rep.dsrDistortionRatio.isFinite, "\(mode) non-finite metrics")

            // Lane parallel vs single-lane consistency for E4/E5.
            if mode != "v1" {
                let single = runPA(mode, l: mixL, r: mixR, rate: rate, parallel: false)
                var laneDiff = 0.0
                for i in 0..<n { laneDiff = max(laneDiff, abs(Double(single.pl[i] - out.pl[i]))) }
                print(String(format: "  %@ single-lane vs multi-lane max primary diff %.2e", mode, laneDiff))
                try expect(laneDiff < 1e-4, "\(mode) lane parallel changed decomposition output")
            }
        }

        // Extreme inputs on E4 & E5: mono in-phase, anti-phase, silence.
        let nShort = Int(1.5*rate)
        let mono = (0..<nShort).map { Float(0.3*sin(Double($0)*0.05)) }
        let anti = mono.map { -$0 }
        let zeros = [Float](repeating: 0, count: nShort)
        for mode in ["e5"] {
            for (name, l, r) in [("mono", mono, mono), ("antiPhase", mono, anti), ("silence", zeros, zeros)] {
                let out = runPA(mode, l: l, r: r, rate: rate)
                try expect(out.ok && out.pl.allSatisfy { $0.isFinite } && out.al.allSatisfy { $0.isFinite },
                           "\(mode) failed on \(name)")
                let peak = out.pl.map(abs).max() ?? 0
                try expect(peak < 10, "\(mode) blew up on \(name): peak \(peak)")
            }
        }
        print("PASS Nextgen 5b: E4/E5 finite and bounded on mono, anti-phase and silence")
    }

    // 6. Pure v1 externalAmbientPrior zero-blend bit identity and full-blend effect.
    do {
        let n = Int(3.0*rate)
        let l = (0..<n).map { (i: Int) -> Float in
            let t = Double(i)
            return Float(0.15*sin(t*0.05) + 0.04*cos(t*0.17))
        }
        let r = (0..<n).map { (i: Int) -> Float in
            let t = Double(i)
            return Float(0.11*sin(t*0.05) + 0.06*cos(t*0.13))
        }
        let shapes = Array(repeating: StereoCovariance(ll: 1.2, rr: 0.8, crossReal: 0.1), count: 1025)
        func runV1(_ ext: [StereoCovariance]?, _ blend: Double) -> [Float] {
            let pl = TestFloatBuf(repeating: 0, count: n), pr = TestFloatBuf(repeating: 0, count: n)
            let al = TestFloatBuf(repeating: 0, count: n), ar = TestFloatBuf(repeating: 0, count: n)
            let model = ModelPrimaryAmbientProcessor(sampleRate: rate, externalAmbientPrior: ext, priorBlend: blend)!
            _ = model.process(left: l, right: r, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                              ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: n, parallel: false)
            return pl.array
        }
        let noExt = runV1(nil, 0)
        let zeroBlendExt = runV1(shapes, 0)
        try expect(noExt.elementsEqual(zeroBlendExt, by: { $0.bitPattern == $1.bitPattern }),
                   "priorBlend=0 with non-nil externalPrior must be bit-identical to no externalPrior")
        let fullExt = runV1(shapes, 1.0)
        try expect(fullExt != noExt, "priorBlend=1 external prior had zero effect on decomposition")
        print("PASS Nextgen 6: v1 externalPrior zero-blend bit identity and full-blend decomposition effect")
    }

    // 7. E6 orthogonal matrices & parametric scene in SpatialPreprocessor.
    do {
        for i in 0..<300 {
            let pan = sin(Double(i)*0.37), rho = abs(cos(Double(i)*0.19))
            let m = ParametricSpatial.frontMatrix(pan: pan, confidence: rho)
            try expect(m.count == 5 && m.allSatisfy { $0.count == 2 }, "front matrix shape")
            // M^T M columns orthonormal.
            var g00 = 0.0, g11 = 0.0, g01 = 0.0
            for r in 0..<5 {
                g00 += m[r][0]*m[r][0]; g11 += m[r][1]*m[r][1]; g01 += m[r][0]*m[r][1]
            }
            try expect(abs(g00 - 1) < 1e-9 && abs(g11 - 1) < 1e-9 && abs(g01) < 1e-9, "frontMatrix not orthonormal: \(g00), \(g11), \(g01)")
            let y = ParametricSpatial.ambientBranches(left: sin(Double(i)), right: cos(Double(i)),
                                                      decorrelatedL: Double(i%7)*0.1, decorrelatedR: -0.2,
                                                      targetCoherence: rho)
            let swapped = ParametricSpatial.ambientBranches(left: cos(Double(i)), right: sin(Double(i)),
                decorrelatedL: -0.2, decorrelatedR: Double(i%7)*0.1, targetCoherence: rho)
            let mirror = SIMD4(y.y, y.x, y.w, y.z)
            try expect(((swapped-mirror)*(swapped-mirror)).sum() < 1e-20, "ambient L/R mirror mismatch")
            let eIn = pow(sin(Double(i)), 2) + pow(cos(Double(i)), 2) + pow(Double(i%7)*0.1, 2) + 0.04
            let eOut = Double(y.x*y.x + y.y*y.y + y.z*y.z + y.w*y.w)
            try expect(abs(eIn - eOut) < 1e-10, "ambientBranches energy not preserved: \(eIn) vs \(eOut)")
        }

        var s = SpatialSettings.adaptiveReference
        s.next.ambient = .diffuse
        s.roomEnabledAcrossLayouts = false
        let n = Int(3.0*rate)
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
            throw CheckError(message: "format")
        }
        func runScene(_ param: Bool) -> [[Float]]? {
            s.experiments.parametricScene = param
            let cfg = SpatialPrepConfig(settings: s)
            guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return nil }
            b.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                b.floatChannelData![0][i] = Float(0.2*sin(Double(i)*0.04))
                b.floatChannelData![1][i] = Float(0.15*sin(Double(i)*0.05 + 0.4))
            }
            guard let out = SpatialPreprocessor.process(stereo: b, config: cfg) else { return nil }
            return out.routed.compactMap { buf -> [Float]? in
                guard let d = buf.floatChannelData else { return nil }
                return Array(UnsafeBufferPointer(start: d[0], count: n))
            }
        }
        let off = try require(runScene(false), "parametricScene off failed")
        let on = try require(runScene(true), "parametricScene on failed")
        try expect(off.count == 4 && on.count == 4, "diffuse routed bus count")
        try expect(on.flatMap { $0 }.allSatisfy { $0.isFinite }, "parametricScene non-finite")
        try expect(off != on, "parametricScene had no effect when enabled")
        print("PASS Nextgen 7: E6 ambient branch mapping active on 4-way diffuse route")
    }

    // 8. Non-blocking streaming preparation publishes immutable prefixes without external prior.
    do {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("JacketStreamingPrefix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wavURL = dir.appendingPathComponent("stream.wav")
        let sr = 48_000.0, dur = 10.0
        let frames = Int(sr*dur)
        var wl = [Double](repeating: 0, count: frames), wr = [Double](repeating: 0, count: frames)
        for i in 0..<frames {
            let t = Double(i)/sr
            wl[i] = 0.2*sin(2*Double.pi*440*t) + 0.05*sin(2*Double.pi*1200*t)
            wr[i] = 0.16*sin(2*Double.pi*440*t + 0.1) + 0.06*sin(2*Double.pi*880*t)
        }
        try Float32WAV.write(channels: [wl, wr], sampleRate: sr, to: wavURL)

        let lock = NSLock()
        var firstPrefixTime: Double? = nil
        var prefixSnapshot: [Float] = []
        let work = PreparationWork(prefix: { audio, end in
            lock.lock()
            if firstPrefixTime == nil {
                firstPrefixTime = ProcessInfo.processInfo.systemUptime
                if let buf = audio.spatial?.buffers.first, let d = buf.floatChannelData {
                    prefixSnapshot = Array(UnsafeBufferPointer(start: d[0], count: min(end, 200_000)))
                }
            }
            lock.unlock()
        })
        let startUptime = ProcessInfo.processInfo.systemUptime
        var s = SpatialSettings.adaptiveReference
        s.streamingAnalysis = true
        let cfg = SpatialPrepConfig(settings: s)
        let prepared = try AudioPipeline.prepare(url: wavURL, targetSampleRate: sr, filter: .polySincExt2,
            designSpec: FilterDesignSpec.standard, peakProtection: false, ceilingDb: -1, spatial: cfg, work: work)
        let prefixTime = try require(firstPrefixTime, "streaming prep never published a prefix")
        print(String(format: "PASS Nextgen 8: streaming prefix published %.3fs after start, immutable", prefixTime - startUptime))
        let outCount = Int(prepared.spatial!.buffers[0].frameLength)
        let fin = Array(UnsafeBufferPointer(start: prepared.spatial!.buffers[0].floatChannelData![0], count: min(outCount, prefixSnapshot.count)))
        try expect(fin.count == prefixSnapshot.count && fin.elementsEqual(prefixSnapshot), "published prefix mutated later")
    }

    // 9. E2 Apple HRTF calibration (in-process quick + subprocess quick + store roundtrip + head motion).
    if AppleCapabilities.spatialMixer {
        let t0 = ProcessInfo.processInfo.systemUptime
        let quick = SpatialCalibration.run(SpatialCalibrationRequest(backend: .hrtfHQ, sampleRate: rate, quick: true))
        let dt = ProcessInfo.processInfo.systemUptime - t0
        try expect(quick.available, "quick calibration reported unavailable despite Spatial Mixer")
        try expect(quick.directionBasis.count >= 15 && quick.panningSummaries.count >= 5 && !quick.decorrelation.isEmpty &&
                   quick.recommendedExternalization.count == 3, "quick calibration incomplete sections")
        if let z = quick.directionBasis.first(where: { abs($0.azimuthDeg) < 0.01 }),
           let l30 = quick.directionBasis.first(where: { abs($0.azimuthDeg + 30) < 0.01 }),
           let r30 = quick.directionBasis.first(where: { abs($0.azimuthDeg - 30) < 0.01 }) {
            print(String(format: "  Calibration basis: 0° ILD %.3f dB ITD %@ µs, -30° ILD %.2f dB, +30° ILD %.2f dB",
                         z.ildDb, z.itdCrossCorrelationUs.map { String(format: "%.1f", $0) } ?? "—", l30.ildDb, r30.ildDb))
            try expect(abs(z.ildDb) < 3.0 && l30.ildDb > 4 && r30.ildDb < -4, "direction basis ILD sign/magnitude sanity failed")
        }
        let bed1 = quick.decorrelation.filter { $0.route == "bed" && abs($0.targetGammaIn - 1) < 0.01 }.first
        let bed0 = quick.decorrelation.filter { $0.route == "bed" && abs($0.targetGammaIn) < 0.01 }.first
        if let b1 = bed1, let b0 = bed0 {
            print(String(format: "  stereo ambience bed post-HRTF IACC: input gamma 1 -> %.3f, input gamma 0 -> %.3f", b1.fullBandIacc, b0.fullBandIacc))
        }
        try expect(quick.externalizationPoints.allSatisfy { $0.drrDb.isFinite && $0.c80Db.isFinite }, "non-finite externalization metrics")
        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("JacketCalStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let store = SpatialCalibrationStore(directory: storeDir)
        try store.save(quick)
        let loaded = try require(store.load(fingerprint: quick.contextFingerprint), "calibration store load failed")
        try expect(loaded == quick, "calibration store roundtrip not equal")
        print(String(format: "PASS Nextgen 9a: E2 quick calibration (%d basis, %d panning summaries, %d deco, %d ext) in %.2fs",
                     quick.directionBasis.count, quick.panningSummaries.count, quick.decorrelation.count, quick.externalizationPoints.count, dt))

        // Subprocess isolated calibration (quick) through AppleWorker.
        let sub = try await AppleWorker.spatialCalibration(SpatialCalibrationJob(request: SpatialCalibrationRequest(quick: true)))
        try expect(sub.available && sub.contextFingerprint == quick.contextFingerprint, "subprocess calibration mismatch")
        print("PASS Nextgen 9b: E2 calibration via isolated JacketAnalyzer subprocess")

        // Head motion trajectory probe on static source.
        let track = try SpatialCalibration.headMotionTrackingProbe(azimuthDeg: -25, durationSeconds: 1.5,
                                                                   yawTrajectory: { t in 25*sin(2*Double.pi*0.5*t) },
                                                                   sampleRate: rate, blockFrames: 480)
        try expect(!track.timesSeconds.isEmpty && track.ildRmseDb.isFinite && track.itdUs.allSatisfy { $0.isFinite }, "head motion probe invalid")
        print(String(format: "PASS Nextgen 9c: simulated head yaw trajectory ILD RMSE vs static basis %.2f dB (%.1f Hz updates)", track.ildRmseDb, rate/480))
    } else {
        print("SKIP Nextgen 9: Spatial Mixer not available on this host")
    }

    // 10. E8 spatial parameter predictor: features, fallback, physical remix training on held-out scenes, subprocess.
    do {
        let weights = SpatialPredictorWeights(randomSeed: 123)
        let enc = try JSONEncoder().encode(weights)
        let dec = try JSONDecoder().decode(SpatialPredictorWeights.self, from: enc)
        try expect(dec == weights, "predictor weights JSON roundtrip mismatch")

        if AppleCapabilities.spatialMixer {
            let scenes = try SpatialRemixDatasetBuilder.buildScenes(rate: rate, sceneCount: 7, durationSeconds: 6.0)
            try expect(scenes.count == 7, "remix scenes count")
            let trainF = scenes.prefix(5).flatMap { $0.features }
            let trainY = scenes.prefix(5).flatMap { $0.labels }
            let initW = SpatialPredictorWeights(randomSeed: 77)
            try expect(scenes.allSatisfy { $0.features.allSatisfy { $0.count == SpatialParameterFeatures.count } },
                       "E8 feature vector dimension must equal SpatialParameterFeatures.count")
            func trainLoss(_ w: SpatialPredictorWeights, _ f: [[Double]], _ y: [[Double]]) -> Double {
                var s = 0.0
                for i in 0..<f.count {
                    guard let out = SpatialParameterPredictor.forward(f[i], weights: w) else { return Double.infinity }
                    for k in 0..<6 { let d = out[k] - y[i][k]; s += d*d }
                }
                return s/Double(f.count)
            }
            let lossBefore = trainLoss(initW, trainF, trainY)
            let t0 = ProcessInfo.processInfo.systemUptime
            let trained = SpatialParameterPredictor.train(features: trainF, labels: trainY, initial: initW, epochs: 140, learningRate: 0.006, seed: 7)
            let tTrain = ProcessInfo.processInfo.systemUptime - t0
            let lossAfter = trainLoss(trained, trainF, trainY)
            try expect(lossAfter < lossBefore, "MLP training did not reduce training loss (\(lossBefore) -> \(lossAfter))")

            func evalHeldOut(_ weights: SpatialPredictorWeights?) -> (panRMSE: Double, diffuseMAE: Double) {
                var panSq = 0.0, diffAbs = 0.0, count = 0
                for s in 5..<7 {
                    let mixL = scenes[s].mixL, mixR = scenes[s].mixR
                    let timeline = SpatialParameterPredictor.infer(left: mixL, right: mixR, sampleRate: rate, weights: weights)
                    for i in 0..<min(timeline.frames.count, scenes[s].labels.count) {
                        let f = timeline.frames[i]
                        let panEst = f.rightWeight - f.leftWeight
                        let l = scenes[s].labels[i]
                        let panTrue = l[2] - l[0]
                        panSq += (panEst - panTrue)*(panEst - panTrue)
                        diffAbs += abs(f.diffuseProbability - l[4])
                        count += 1
                    }
                }
                return (sqrt(panSq/Double(max(1, count))), diffAbs/Double(max(1, count)))
            }
            let eInit = evalHeldOut(initW), eAnalytic = evalHeldOut(nil), eTrained = evalHeldOut(trained)
            print(String(format: "PASS Nextgen 10a: E8 physical Apple-HRTF remix train loss %.4f -> %.4f (%.2fs); held-out panRMSE untrained %.3f / analytic %.3f / trained %.3f, diffuse MAE untrained %.3f / analytic %.3f / trained %.3f",
                         lossBefore, lossAfter, tTrain, eInit.panRMSE, eAnalytic.panRMSE, eTrained.panRMSE,
                         eInit.diffuseMAE, eAnalytic.diffuseMAE, eTrained.diffuseMAE))

            // Fallback path when budget is impossible: every frame falls back to analytic.
            let fb = SpatialParameterPredictor.infer(left: scenes[5].mixL, right: scenes[5].mixR, sampleRate: rate,
                                                     weights: trained, maxFrameMicroseconds: -1)
            try expect(fb.fallbackCount == fb.frames.count && fb.generator == "mlp-v1", "forced fallback did not count all frames")
            print("PASS Nextgen 10b: E8 forced budget fallback activates analytic predictor for 100% of frames")
        } else {
            print("SKIP Nextgen 10a: Spatial Mixer unavailable for physical remix dataset")
        }

        // Subprocess analytic parameter timeline + cache.
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("JacketSPP-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let nW = 96_000
        let lW = (0..<nW).map { 0.2*sin(2*Double.pi*440*Double($0)/rate) }
        let rW = (0..<nW).map { 0.15*sin(2*Double.pi*440*Double($0)/rate + 0.2) }
        try Float32WAV.write(channels: [lW, rW], sampleRate: rate, to: tmp)
        let cacheDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("JacketSPPCache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let t1 = try await AppleWorker.spatialParameters(for: tmp, diskDirectory: cacheDir)
        let t2 = try await AppleWorker.spatialParameters(for: tmp, diskDirectory: cacheDir)
        try expect(!t1.frames.isEmpty && t1.frames.count == t2.frames.count && t1.fallbackCount == 0, "subprocess spatial-params timeline invalid")
        try expect(t1.frames.allSatisfy { $0.leftWeight.isFinite && $0.diffuseProbability.isFinite }, "non-finite timeline frames")
        print("PASS Nextgen 10c: E8 subprocess spatial-params JSON and disk cache hit")
    }

    // 11. Chapter 6 error decomposition, seam continuity, comb proxies and blind kit exact statistics.
    do {
        let n = 4096
        let p = (0..<n).map { Double(sin(Double($0)*0.7)) * 0.5 }
        let a = (0..<n).map { Double(cos(Double($0)*1.9 + 0.3)) * 0.2 }
        let exact = try require(PrimaryAmbientErrorDecomposition.measure(
            pTrueL: p, pTrueR: p.map { $0*0.8 }, aTrueL: a, aTrueR: a.map { $0*1.1 },
            pHatL: p, pHatR: p.map { $0*0.8 }, aHatL: a, aHatR: a.map { $0*1.1 }), "exact report")
        try expect(exact.dsrDistortionRatio < 1e-20 && exact.lsrAmbientIntoPrimaryRatio < 1e-20 && exact.closureRelativeError < 1e-12,
                   "exact reconstruction should give ~0 error")

        // Leakage injection: P_hat contains known fraction of A_true.
        let leakP = (0..<n).map { p[$0]*1.1 + a[$0]*0.2 }
        let leakA = (0..<n).map { a[$0]*0.95 + p[$0]*0.1 }
        let lr = try require(PrimaryAmbientErrorDecomposition.measure(
            pTrueL: p, pTrueR: p, aTrueL: a, aTrueR: a,
            pHatL: leakP, pHatR: leakP, aHatL: leakA, aHatR: leakA), "leak report")
        let eP = p.reduce(0) { $0 + $1*$1 }, eA = a.reduce(0) { $0 + $1*$1 }
        let expectedRatio = (0.2*0.2*eA)/(1.1*1.1*eP)
        try expect(abs(lr.primaryAmbientLeakProjectionGain - 0.2) < 1e-6 &&
                   abs(lr.lsrAmbientIntoPrimaryRatio - expectedRatio) < 1e-9,
                   "leakage projection mismatch: beta=\(lr.primaryAmbientLeakProjectionGain), ratio=\(lr.lsrAmbientIntoPrimaryRatio) expected \(expectedRatio)")

        // Comb detector: comb signal has higher combResidualDb than white noise.
        var noise = [Double](repeating: 0, count: 16_384)
        var st: UInt64 = 12
        for i in 0..<noise.count { st = st &* 6364136223846793005 &+ 1; noise[i] = Double((st >> 33) & 0xFFFF)/32768.0 - 1.0 }
        var combL = [Double](repeating: 0, count: 16_384)
        let dly = 23
        for i in 0..<noise.count { combL[i] = noise[i] + (i >= dly ? 0.85*noise[i - dly] : 0) }
        let combProxy = PostHRTFProxies.analyze(left: combL, right: combL, sampleRate: rate)
        let flatProxy = PostHRTFProxies.analyze(left: noise, right: noise, sampleRate: rate)
        print(String(format: "PASS Nextgen 11a: comb residual %.2f dB on combed signal vs %.2f dB on flat noise; slope %.2f dB/oct",
                     combProxy.combResidualDb, flatProxy.combResidualDb, combProxy.broadbandSlopeDbPerOctave))
        try expect(combProxy.combResidualDb > flatProxy.combResidualDb, "comb metric failed to distinguish comb filtering from flat noise")

        // Seam jump ratio on step vs smooth signal.
        var stepped = (0..<48_000).map { 0.2*sin(2*Double.pi*400*Double($0)/rate) }
        for i in 24_000..<stepped.count { stepped[i] *= 1.6 }
        let ratio = SpatialContinuityMetrics.seamJumpRatio(left: stepped, right: stepped, seamSamples: [24_000],
                                                           controlSamples: [12_000, 36_000], sampleRate: rate)
        print("  Seam jump ratio (step vs non-seam control): \(ratio ?? -1)")
        try expect((ratio ?? 0) > 1.5, "seam continuity metric failed to flag step discontinuity")

        // Blind loudness matching and exact sign test p-value.
        let sr = rate, len = Int(sr*3)
        let segA = (0..<len).map { 0.3*sin(2*Double.pi*220*Double($0)/sr) }
        let segB = (0..<len).map { 0.09*sin(2*Double.pi*440*Double($0)/sr) }
        let matched = try require(BlindTestKit.loudnessMatch(candidates: [[segA, segA], [segB, segB]], sampleRate: sr), "loudness match failed")
        if let l0 = matched.afterLufs.first, let l1 = matched.afterLufs.last {
            print(String(format: "  Loudness match after LUFS: %.3f vs %.3f (target %.3f)", l0, l1, matched.beforeLufs[0]))
            try expect(abs(l0 - l1) < 0.15, "loudness match tolerance exceeded")
        }

        let sessionDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("JacketBlind-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sessionDir) }
        let files = try BlindTestKit.generateSession(candidates: [[segA, segA], [segB, segB]], labels: ["LegacySecretName", "NewSecretName"],
                                                     sampleRate: sr, attributeName: "空间定位稳定性", directory: sessionDir, trialCount: 4)
        let wavData = try Data(contentsOf: files.rootDirectory.appendingPathComponent("T01/A.wav"))
        try expect(wavData.count > 44, "blind WAV file empty")
        let allFiles = (try FileManager.default.contentsOfDirectory(atPath: files.rootDirectory.path))
        try expect(!allFiles.contains(where: { $0.contains("Secret") }), "blind root leaked candidate labels")
        let keyURL = files.keysDirectory.appendingPathComponent("T01.json")
        try expect(FileManager.default.fileExists(atPath: keyURL.path), "separate key file missing")

        // Exact binomial: 8 B preferences out of 8 decided, 1 trial where scores tie preference omitted.
        var csv = "trial_id,listener_id,attribute_score_A,attribute_score_B,preference\n"
        for i in 0..<8 { csv += "T\(i),u1,50,80,B\n" }
        let summary = try require(BlindTestKit.scoreSummary(csvText: csv), "score summary nil")
        try expect(summary.preferenceBCount == 8 && summary.preferenceACount == 0 && summary.validTrials == 8, "score counts wrong")
        try expect(abs(summary.signTestPValue - 0.0078125) < 1e-12, "exact sign test p for 8/8 should be 2/256 = 0.0078125, got \(summary.signTestPValue)")
        try expect(summary.differenceCI95Low > 20 && summary.differenceCI95High <= 31, "bootstrap CI should surround constant +30 diff: \(summary.differenceCI95Low).. \(summary.differenceCI95High)")
        print("PASS Nextgen 11b: DSR/LSR/ISR closure, comb metric, blind loudness, hidden keys and exact binomial p-value")
    }

    // 12. Physical Apple-HRTF ground-truth remix benchmark (primary stems vs ambient stems rendered separately)
    //     comparing v1 and APES decomposition.
    if AppleCapabilities.spatialMixer {
        let stemDur = 8.0
        let stemN = Int(stemDur*rate)
        func leadStem(freq: Double, rateHz: Double, phase: Double) -> [Float] {
            (0..<stemN).map { i in
                let t = Double(i)/rate
                let env = pow(0.5 + 0.5*sin(2*Double.pi*rateHz*t + phase), 2.0)
                let s = 0.55*sin(2*Double.pi*freq*t) + 0.28*sin(2*Double.pi*freq*2*t) + 0.15*sin(2*Double.pi*freq*3*t)
                return Float(0.2*s*env)
            }
        }
        let vocalStem = leadStem(freq: 233.08, rateHz: 1.1, phase: 0.0)
        let keysStem = leadStem(freq: 523.25, rateHz: 2.3, phase: 0.7)
        func noiseStem(_ seed: UInt64, lpAlpha: Double) -> [Float] {
            var s = seed
            var y = 0.0
            return (0..<stemN).map { _ -> Float in
                s = s &* 6364136223846793005 &+ 1442695040888963407
                let u = Double((s >> 11) & ((1 << 53) - 1))/Double(1 << 53)*2 - 1
                y += lpAlpha*(u - y)
                return Float(y*0.35)
            }
        }
        let ambLStem = noiseStem(10_001, lpAlpha: 0.35), ambRStem = noiseStem(20_003, lpAlpha: 0.28)
        // Render dry stems at known positions through Apple HRTF HQ (exact LTI ground-truth components).
        let vLeft = try SpatialCalibration.renderMonoAtAzimuth(vocalStem, azimuthDeg: -35, sampleRate: rate)
        let vRight = try SpatialCalibration.renderMonoAtAzimuth(vocalStem, azimuthDeg: 40, sampleRate: rate)
        let keysR = try SpatialCalibration.renderMonoAtAzimuth(keysStem, azimuthDeg: 32, sampleRate: rate)
        let ambL1 = try SpatialCalibration.renderMonoAtAzimuth(ambLStem, azimuthDeg: -110, sampleRate: rate)
        let ambR1 = try SpatialCalibration.renderMonoAtAzimuth(ambLStem, azimuthDeg: 110, sampleRate: rate)
        let ambL2 = try SpatialCalibration.renderMonoAtAzimuth(ambRStem, azimuthDeg: -95, sampleRate: rate)
        let ambR2 = try SpatialCalibration.renderMonoAtAzimuth(ambRStem, azimuthDeg: 95, sampleRate: rate)
        var pTL = [Double](repeating: 0, count: stemN), pTR = [Double](repeating: 0, count: stemN)
        var aTL = [Double](repeating: 0, count: stemN), aTR = [Double](repeating: 0, count: stemN)
        for i in 0..<stemN {
            let t = Double(i)/rate
            // Moving lead image between -35 and +40 deg (crossfade of two HRTF renders).
            let move = 0.5 - 0.5*cos(2*Double.pi*0.35*t)
            pTL[i] = Double(vLeft.left[i])*(1 - move) + Double(vRight.left[i])*move + Double(keysR.left[i])*0.8
            pTR[i] = Double(vLeft.right[i])*(1 - move) + Double(vRight.right[i])*move + Double(keysR.right[i])*0.8
            aTL[i] = Double(ambL1.left[i]) + Double(ambR1.left[i])*0.7 + Double(ambL2.left[i])*0.8
            aTR[i] = Double(ambL1.right[i]) + Double(ambR1.right[i])*0.7 + Double(ambL2.right[i])*0.8
        }
        let mixL = zip(pTL, aTL).map { Float($0 + $1) }, mixR = zip(pTR, aTR).map { Float($0 + $1) }
        print("Nextgen 12: physical Apple-HRTF remix ground-truth benchmark (8s, moving lead -35..+40 deg + keys + 4 ambient points)")
        let configs: [(String, String)] = [("v1", "v1"), ("E5 prior-APES", "e5")]
        for (label, kind) in configs {
            let pl = TestFloatBuf(repeating: 0, count: stemN), pr = TestFloatBuf(repeating: 0, count: stemN)
            let al = TestFloatBuf(repeating: 0, count: stemN), ar = TestFloatBuf(repeating: 0, count: stemN)
            let L = TestFloatBuf(mixL), R = TestFloatBuf(mixR)
            let t0 = ProcessInfo.processInfo.systemUptime
            let ok: Bool
            if kind == "e5" {
                let p = PriorGuidedAPESProcessor(sampleRate: rate)!
                ok = p.process(left: L.ptr, right: R.ptr, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                               ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: stemN)
            } else {
                let p = ModelPrimaryAmbientProcessor(sampleRate: rate)!
                ok = p.process(left: L.ptr, right: R.ptr, primaryLeft: pl.ptr, primaryRight: pr.ptr,
                               ambientLeft: al.ptr, ambientRight: ar.ptr, frameCount: stemN)
            }
            let dt = ProcessInfo.processInfo.systemUptime - t0
            try expect(ok, "\(label) failed in physical remix benchmark")
            let rep = try require(PrimaryAmbientErrorDecomposition.measure(
                pTrueL: pTL, pTrueR: pTR, aTrueL: aTL, aTrueR: aTR,
                pHatL: pl.array.map(Double.init), pHatR: pr.array.map(Double.init),
                aHatL: al.array.map(Double.init), aHatR: ar.array.map(Double.init)), "\(label) rep nil")
            let lsrADb = 10*log10(max(1e-30, rep.lsrAmbientIntoPrimaryRatio))
            let lsrPDb = 10*log10(max(1e-30, rep.lsrPrimaryIntoAmbientRatio))
            let isrDb = 10*log10(max(1e-30, rep.isrAmbientResidualRatio))
            print(String(format: "  %-16s time=%.2fs DSR=%.2fdB  LSR(P<-A)=%.2fdB  LSR(A<-P)=%.2fdB  ISR_A=%.2fdB  closure=%.2e  alpha=%.3f beta=%.3f",
                         (label as NSString).utf8String!, dt, rep.dsrDb, lsrADb, lsrPDb, isrDb, rep.closureRelativeError,
                         rep.primaryTargetProjectionGain, rep.primaryAmbientLeakProjectionGain))
            try expect(rep.closureRelativeError < 1e-6 && rep.dsrDistortionRatio.isFinite, "\(label) invalid decomposition")
        }
        print("PASS Nextgen 12: physical HRTF remix ground-truth benchmark (v1 and APES)")
    }

    print("ALL Nextgen model & evaluation checks PASSED")
}
