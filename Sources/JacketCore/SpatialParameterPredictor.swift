import Accelerate
import AVFAudio
import CryptoKit
import Foundation

// MARK: - E8 spatial parameter timeline models & persistence

public struct SpatialParameterFrame: Codable, Equatable, Sendable {
    public var timeSeconds: Double
    public var leftWeight: Double
    public var centerWeight: Double
    public var rightWeight: Double
    public var spread: Double
    public var diffuseProbability: Double
    public var confidence: Double
}

public struct SpatialParameterTimeline: Codable, Equatable, Sendable {
    public var sampleRate: Double
    public var hopSeconds: Double
    public var modelVersion: String
    public var generator: String          // "analytic" or "mlp-v1"
    public var frames: [SpatialParameterFrame]
    public var fallbackCount: Int
}

public struct SpatialPredictorWeights: Codable, Equatable, Sendable {
    public var version = "spp-lite-mlp-v1"
    public var inputCount: Int
    public var hiddenCount: Int
    public var outputCount: Int = 6
    public var w1: [Double]   // inputCount * hiddenCount (row-major per input)
    public var b1: [Double]
    public var w2: [Double]   // hiddenCount * outputCount
    public var b2: [Double]

    public init(randomSeed: UInt64, inputCount: Int = SpatialParameterFeatures.count,
                hiddenCount: Int = 24) {
        self.inputCount = inputCount; self.hiddenCount = hiddenCount
        var state = randomSeed &+ 1
        func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 11) & ((1 << 53) - 1))/Double(1 << 53)
        }
        let scale1 = (2.0/Double(inputCount)).squareRoot()
        w1 = (0..<(inputCount*hiddenCount)).map { _ in (uniform()*2 - 1)*scale1 }
        b1 = [Double](repeating: 0, count: hiddenCount)
        let scale2 = (1.0/Double(hiddenCount)).squareRoot()
        w2 = (0..<(hiddenCount*6)).map { _ in (uniform()*2 - 1)*scale2*0.6 }
        b2 = [Double](repeating: 0, count: 6)
    }

    /// Deterministic cache key for weights (version + parameter digest).
    public var fingerprint: String {
        let raw = "\(version)|\(inputCount)|\(hiddenCount)|\(w1.map { String(format: "%.4f", $0) }.joined(separator: ","))"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24).description
    }
}

public enum SpatialPredictorCache {
    public static func cacheKey(filePath: String, size: Int, mtime: Double,
                                modelFingerprint: String) -> String {
        let raw = "spatial-params|\(filePath)|\(size)|\(String(format: "%.6f", mtime))|\(modelFingerprint)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Feature extraction (18 subband/spatial/spectral features per frame)

public enum SpatialParameterFeatures {
    public static let count = 18
    public static let bandRanges: [(Double, Double)] = [
        (150, 350), (350, 800), (800, 1800), (1800, 4000), (4000, 8000), (8000, 14000)
    ]
    public static func hopSize(sampleRate: Double) -> Int {
        max(64, Int((0.04*sampleRate).rounded())) // 40 ms media-time hop
    }
    public static func fftSize(sampleRate: Double) -> Int {
        ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate)
    }

    public static func extract(left: [Float], right: [Float], sampleRate: Double) -> [[Double]] {
        guard left.count == right.count, !left.isEmpty, sampleRate > 0 else { return [] }
        let n = fftSize(sampleRate: sampleRate), h = hopSize(sampleRate: sampleRate)
        let log2N = vDSP_Length(n.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetupD(log2N, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetupD(setup) }
        let win = (0..<n).map { 0.5 - 0.5*cos(2*Double.pi*Double($0)/Double(n)) }
        var out: [[Double]] = []
        let frames = max(1, (left.count + h - 1)/h)
        var prevMag = [Double](repeating: 0, count: n/2 + 1)
        var realL = [Double](repeating: 0, count: n), imagL = realL, realR = realL, imagR = realL
        for m in 0..<frames {
            let start = m*h
            for i in 0..<n {
                let idx = start + i - n/4
                let w = idx >= 0 && idx < left.count ? win[i] : 0
                realL[i] = idx >= 0 && idx < left.count ? Double(left[idx])*w : 0
                realR[i] = idx >= 0 && idx < right.count ? Double(right[idx])*w : 0
                imagL[i] = 0; imagR[i] = 0
            }
            realL.withUnsafeMutableBufferPointer { r in
                imagL.withUnsafeMutableBufferPointer { im in
                    var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zipD(setup, &s, 1, log2N, FFTDirection(FFT_FORWARD))
                }
            }
            realR.withUnsafeMutableBufferPointer { r in
                imagR.withUnsafeMutableBufferPointer { im in
                    var s = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zipD(setup, &s, 1, log2N, FFTDirection(FFT_FORWARD))
                }
            }
            let bins = n/2 + 1
            var mag = [Double](repeating: 0, count: bins)
            var el = [Double](repeating: 0, count: 6), er = el, cr = el, ci = el
            var midE = 0.0, sideE = 0.0, highE = 0.0, totE = 0.0, crossAbsSum = 0.0, powerSum = 0.0
            for k in 1..<bins {
                let xl = realL[k], yl = imagL[k], xr = realR[k], yr = imagR[k]
                let pl = xl*xl + yl*yl, pr = xr*xr + yr*yr
                let crossR = xl*xr + yl*yr, crossI = yl*xr - xl*yr
                mag[k] = (pl + pr).squareRoot()
                let hz = Double(k)*sampleRate/Double(n)
                for b in 0..<6 where hz >= bandRanges[b].0 && hz < bandRanges[b].1 {
                    el[b] += pl; er[b] += pr; cr[b] += crossR; ci[b] += crossI
                }
                let m = (xl + xr)*0.5, s = (xl - xr)*0.5
                midE += m*m + ((yl + yr)*0.5)*((yl + yr)*0.5)
                sideE += s*s + ((yl - yr)*0.5)*((yl - yr)*0.5)
                totE += pl + pr
                if hz >= 2000 { highE += pl + pr }
                crossAbsSum += hypot(crossR, crossI)*2
                powerSum += pl + pr
            }
            var flux = 0.0, ampSum = 0.0
            for k in 1..<bins { flux += max(0, mag[k] - prevMag[k]); ampSum += mag[k] }
            prevMag = mag
            var f: [Double] = []
            for b in 0..<6 {
                let t = el[b] + er[b]
                f.append(t > 1e-18 ? (el[b] - er[b])/t : 0)
            }
            for b in 0..<6 {
                f.append(el[b]*er[b] > 1e-24 ? min(1, hypot(cr[b], ci[b])/(el[b]*er[b]).squareRoot()) : 0)
            }
            f.append(ampSum > 1e-12 ? min(1, flux/ampSum) : 0)
            f.append(powerSum > 1e-18 ? min(1, crossAbsSum/powerSum) : 0)
            f.append(sideE + midE > 1e-20 ? sideE/(sideE + midE) : 0)
            f.append(totE > 1e-20 ? highE/totE : 0)
            f.append(tanh(log(totE/Double(bins) + 1e-15)/6.0))
            let lowShare = totE > 1e-20 ? (el[0] + er[0])/totE : 0
            f.append(f[0]*min(1, lowShare*4))
            out.append(f)
        }
        return out
    }

    /// Pure analytic baseline prediction from 18 features (also fallback).
    public static func analyticPrediction(_ f: [Double]) -> SpatialParameterFrame {
        guard f.count >= count else {
            return SpatialParameterFrame(timeSeconds: 0, leftWeight: 0.2, centerWeight: 0.6, rightWeight: 0.2,
                                         spread: 0.3, diffuseProbability: 0.3, confidence: 0)
        }
        let weights = [0.5, 1.0, 1.3, 1.2, 0.9, 0.5]
        var wSum = 0.0, bal = 0.0, coh = 0.0
        for b in 0..<6 {
            let w = weights[b]*(0.3 + f[6 + b])
            bal += w*f[b]; coh += w*f[6 + b]; wSum += w
        }
        bal = wSum > 0 ? bal/wSum : 0
        coh = wSum > 0 ? coh/wSum : f[13]
        let pan = min(1, max(-1, bal*2.4))
        let flux = f[12]
        let diffuse = min(0.98, max(0.02, (1 - coh)*1.15 + f[14]*0.35 - flux*0.25))
        var wl = max(0.02, -pan), wr = max(0.02, pan)
        var wc = max(0.04, (1 - abs(pan))*coh)
        let sum = wl + wc + wr
        wl /= sum; wc /= sum; wr /= sum
        let spread = min(1, max(0.05, 0.12 + 0.75*diffuse))
        let confidence = min(1, max(0, coh*0.6 + min(1, abs(bal)*1.5)*0.4 - 0.15))
        return SpatialParameterFrame(timeSeconds: 0, leftWeight: wl, centerWeight: wc, rightWeight: wr,
                                     spread: spread, diffuseProbability: diffuse, confidence: confidence)
    }
}

// MARK: - Lightweight MLP inference & training (pure Swift)

public enum SpatialParameterPredictor {
    public static func forward(_ features: [Double], weights w: SpatialPredictorWeights) -> [Double]? {
        guard features.count == w.inputCount else { return nil }
        for v in features where !v.isFinite { return nil }
        var h = [Double](repeating: 0, count: w.hiddenCount)
        for j in 0..<w.hiddenCount {
            var acc = w.b1[j]
            for i in 0..<w.inputCount { acc += features[i]*w.w1[i*w.hiddenCount + j] }
            h[j] = tanh(acc)
        }
        var out = [Double](repeating: 0, count: w.outputCount)
        for k in 0..<w.outputCount {
            var acc = w.b2[k]
            for j in 0..<w.hiddenCount { acc += h[j]*w.w2[j*w.outputCount + k] }
            out[k] = 1/(1 + exp(-min(30, max(-30, acc))))
        }
        return out
    }

    /// Infer timeline. Any non-finite input feature, forward failure, invalid
    /// output, or per-frame compute budget overrun falls back to the analytic
    /// predictor and increments `fallbackCount`.
    public static func infer(left: [Float], right: [Float], sampleRate: Double,
                             weights: SpatialPredictorWeights?,
                             maxFrameMicroseconds: Double = 5_000,
                             modelTag: String? = nil) -> SpatialParameterTimeline {
        let hop = SpatialParameterFeatures.hopSize(sampleRate: sampleRate)
        let feats = SpatialParameterFeatures.extract(left: left, right: right, sampleRate: sampleRate)
        var frames: [SpatialParameterFrame] = []
        var fallback = 0
        for (idx, f) in feats.enumerated() {
            if weights == nil {
                var p = SpatialParameterFeatures.analyticPrediction(f)
                p.timeSeconds = Double(idx*hop)/sampleRate
                frames.append(p)
                continue
            }
            let t0 = ProcessInfo.processInfo.systemUptime
            var predicted: SpatialParameterFrame? = nil
            if let w = weights, let raw = forward(f, weights: w) {
                let elapsedUs = (ProcessInfo.processInfo.systemUptime - t0)*1e6
                let l = raw[0], c = raw[1], r = raw[2]
                let sum = l + c + r
                if elapsedUs <= maxFrameMicroseconds, sum > 1e-4,
                   raw.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) {
                    predicted = SpatialParameterFrame(
                        timeSeconds: Double(idx*hop)/sampleRate,
                        leftWeight: l/sum, centerWeight: c/sum, rightWeight: r/sum,
                        spread: raw[3], diffuseProbability: raw[4], confidence: max(0.1, raw[5]))
                }
            }
            if predicted == nil {
                fallback += 1
                predicted = SpatialParameterFeatures.analyticPrediction(f)
            }
            var p = predicted!
            p.timeSeconds = Double(idx*hop)/sampleRate
            frames.append(p)
        }
        return SpatialParameterTimeline(sampleRate: sampleRate, hopSeconds: Double(hop)/sampleRate,
                                        modelVersion: modelTag ?? (weights == nil ? "analytic-v1" : weights!.fingerprint),
                                        generator: weights == nil ? "analytic" : "mlp-v1",
                                        frames: frames, fallbackCount: fallback)
    }

    /// Train with deterministic-seed mini-batch Adam on feature/label pairs.
    public static func train(features: [[Double]], labels: [[Double]], initial: SpatialPredictorWeights,
                             epochs: Int = 120, learningRate: Double = 0.004, seed: UInt64 = 7) -> SpatialPredictorWeights {
        guard !features.isEmpty, features.count == labels.count else { return initial }
        var w = initial
        let n = features.count
        let paramsCount = w.w1.count + w.b1.count + w.w2.count + w.b2.count
        var m = [Double](repeating: 0, count: paramsCount), v = [Double](repeating: 0, count: paramsCount)
        var step = 0
        var rng = seed &+ 99
        func rand() -> UInt64 { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return rng }
        let batchSize = min(32, n)
        for ep in 1...max(1, epochs) {
            let lr = learningRate*pow(0.985, Double(ep - 1))
            for _ in 0..<max(1, n/batchSize) {
                var gw1 = [Double](repeating: 0, count: w.w1.count)
                var gb1 = [Double](repeating: 0, count: w.b1.count)
                var gw2 = [Double](repeating: 0, count: w.w2.count)
                var gb2 = [Double](repeating: 0, count: w.b2.count)
                for _ in 0..<batchSize {
                    let idx = Int(rand() % UInt64(n))
                    let x = features[idx], y = labels[idx]
                    var h = [Double](repeating: 0, count: w.hiddenCount)
                    for j in 0..<w.hiddenCount {
                        var acc = w.b1[j]
                        for i in 0..<w.inputCount { acc += x[i]*w.w1[i*w.hiddenCount + j] }
                        h[j] = tanh(acc)
                    }
                    var o = [Double](repeating: 0, count: 6)
                    for k in 0..<6 {
                        var acc = w.b2[k]
                        for j in 0..<w.hiddenCount { acc += h[j]*w.w2[j*6 + k] }
                        o[k] = 1/(1 + exp(-min(30, max(-30, acc))))
                    }
                    var dout = [Double](repeating: 0, count: 6)
                    for k in 0..<6 { dout[k] = 2*(o[k] - y[k])*o[k]*(1 - o[k])/Double(6) }
                    for j in 0..<w.hiddenCount {
                        var dh = 0.0
                        for k in 0..<6 {
                            dh += dout[k]*w.w2[j*6 + k]
                            gw2[j*6 + k] += h[j]*dout[k]
                        }
                        let dz = dh*(1 - h[j]*h[j])
                        gb1[j] += dz
                        for i in 0..<w.inputCount { gw1[i*w.hiddenCount + j] += x[i]*dz }
                    }
                    for k in 0..<6 { gb2[k] += dout[k] }
                }
                var flatG = [Double](repeating: 0, count: paramsCount)
                var cursor = 0
                for v in gw1 { flatG[cursor] = v/Double(batchSize); cursor += 1 }
                for v in gb1 { flatG[cursor] = v/Double(batchSize); cursor += 1 }
                for v in gw2 { flatG[cursor] = v/Double(batchSize); cursor += 1 }
                for v in gb2 { flatG[cursor] = v/Double(batchSize); cursor += 1 }
                step += 1
                var flatP = w.w1 + w.b1 + w.w2 + w.b2
                for i in 0..<paramsCount {
                    m[i] = 0.9*m[i] + 0.1*flatG[i]
                    v[i] = 0.999*v[i] + 0.001*flatG[i]*flatG[i]
                    let mh = m[i]/(1 - pow(0.9, Double(step)))
                    let vh = v[i]/(1 - pow(0.999, Double(step)))
                    flatP[i] -= lr*mh/(sqrt(vh) + 1e-8)
                }
                cursor = 0
                for i in 0..<w.w1.count { w.w1[i] = flatP[cursor]; cursor += 1 }
                for i in 0..<w.b1.count { w.b1[i] = flatP[cursor]; cursor += 1 }
                for i in 0..<w.w2.count { w.w2[i] = flatP[cursor]; cursor += 1 }
                for i in 0..<w.b2.count { w.b2[i] = flatP[cursor]; cursor += 1 }
            }
        }
        return w
    }

    /// Extract 6-dim target vector `[leftW, centerW, rightW, spread, diffuse, conf]` from frame.
    public static func targetVector(_ f: SpatialParameterFrame) -> [Double] {
        [f.leftWeight, f.centerWeight, f.rightWeight, f.spread, f.diffuseProbability, max(0.1, f.confidence)]
    }
}

// MARK: - Physical Apple-HRTF remix dataset (MainActor, uses real HRTF graph)

@MainActor
public enum SpatialRemixDatasetBuilder {
    public struct StemSpec {
        public let name: String
        public let azimuthDeg: Double
        public let spread: Double
        public let diffuse: Double
        public let mono: [Float]
    }

    public struct Sample {
        public var features: [Double]
        public var label: SpatialParameterFrame
        public var mixtureLeft: [Float]
        public var mixtureRight: [Float]
    }

    public static func synthesizeStems(sampleRate: Double, durationSeconds: Double = 8.0) -> [StemSpec] {
        let n = Int(durationSeconds*sampleRate)
        func makeTone(freqs: [Double], decay: Double?, noiseMix: Double, seed: UInt64) -> [Float] {
            var state = seed &+ 7
            func uniform() -> Double {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Double((state >> 11) & ((1 << 53) - 1))/Double(1 << 53)
            }
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let t = Double(i)/sampleRate
                var v = 0.0
                for (k, f) in freqs.enumerated() { v += sin(2*Double.pi*f*t + Double(k)*0.7)/Double(k + 1) }
                if let decay {
                    let phase = t.truncatingRemainder(dividingBy: decay)
                    v *= exp(-phase/0.06)*0.8
                }
                v = v*(1 - noiseMix) + (uniform()*2 - 1)*noiseMix*0.7
                // Envelope activity so not every stem is active everywhere.
                let gate = 0.5 + 0.5*sin(2*Double.pi*t*(0.23 + Double(seed%5)*0.07))
                out[i] = Float(v*gate*0.16)
            }
            return out
        }
        let bass = (0..<n).map { i -> Float in
            let t = Double(i)/sampleRate
            return Float(0.2*sin(2*Double.pi*82.4*t)*sin(2*Double.pi*110*t)*(0.5 + 0.5*sin(2*Double.pi*0.4*t)))
        }
        return [
            StemSpec(name: "centerVocal", azimuthDeg: 0, spread: 0.08, diffuse: 0.04, mono: makeTone(freqs: [220, 440, 660], decay: nil, noiseMix: 0.04, seed: 11)),
            StemSpec(name: "leftStrings", azimuthDeg: -38, spread: 0.12, diffuse: 0.05, mono: makeTone(freqs: [330, 495, 660], decay: nil, noiseMix: 0.05, seed: 23)),
            StemSpec(name: "rightLead", azimuthDeg: 42, spread: 0.1, diffuse: 0.05, mono: makeTone(freqs: [587, 880, 1174], decay: nil, noiseMix: 0.06, seed: 37)),
            StemSpec(name: "innerLeftKeys", azimuthDeg: -20, spread: 0.1, diffuse: 0.04, mono: makeTone(freqs: [262, 524], decay: 0.8, noiseMix: 0.02, seed: 41)),
            StemSpec(name: "transientDrums", azimuthDeg: 26, spread: 0.14, diffuse: 0.08, mono: makeTone(freqs: [120, 900], decay: 0.25, noiseMix: 0.45, seed: 53)),
            StemSpec(name: "bass", azimuthDeg: -12, spread: 0.06, diffuse: 0.03, mono: bass)
        ]
    }

    /// Render stems once through Apple HRTF at known azimuths, then mix the
    /// binaural renders with time-varying gain envelopes (exact LTI superposition
    /// for static sources, physically real Apple HRTF mixtures, not ideal pan).
    public static func buildScenes(rate: Double = 48_000, sceneCount: Int = 9,
                                   durationSeconds: Double = 8.0) throws -> [(features: [[Double]], labels: [[Double]], mixL: [Float], mixR: [Float])] {
        let stems = synthesizeStems(sampleRate: rate, durationSeconds: durationSeconds)
        // Render each stem at two azimuth variants so training sees position diversity.
        var rendered: [(stem: StemSpec, l: [Float], r: [Float])] = []
        for st in stems {
            let (l, r) = try SpatialCalibration.renderMonoAtAzimuth(st.mono, azimuthDeg: st.azimuthDeg, sampleRate: rate)
            rendered.append((st, l, r))
        }
        var scenes: [(features: [[Double]], labels: [[Double]], mixL: [Float], mixR: [Float])] = []
        let n = Int(durationSeconds*rate)
        for scene in 0..<sceneCount {
            // Deterministic per-scene gain envelopes and active subsets.
            var mixL = [Float](repeating: 0, count: n), mixR = [Float](repeating: 0, count: n)
            var gains = [[Double]](repeating: [Double](repeating: 0, count: n), count: stems.count)
            for (j, st) in stems.enumerated() {
                let activePhase = Double(scene*7 + j*13)
                for i in 0..<n {
                    let t = Double(i)/rate
                    let env = max(0, sin(2*Double.pi*t*(0.12 + 0.03*Double((j + scene)%4)) + activePhase))
                    let gate: Double = (scene + j) % 5 == 0 ? 0 : (0.15 + 1.1*env)
                    gains[j][i] = gate
                    mixL[i] += rendered[j].l[i]*Float(gate)
                    mixR[i] += rendered[j].r[i]*Float(gate)
                }
                _ = st
            }
            let feats = SpatialParameterFeatures.extract(left: mixL, right: mixR, sampleRate: rate)
            let hop = SpatialParameterFeatures.hopSize(sampleRate: rate)
            let winN = SpatialParameterFeatures.fftSize(sampleRate: rate)
            var labels: [[Double]] = []
            for (m, _) in feats.enumerated() {
                let start = m*hop
                var sumL = 0.0, sumC = 0.0, sumR = 0.0, sumSpread = 0.0, sumDiff = 0.0, totE = 0.0
                for j in 0..<stems.count {
                    var e = 0.0
                    for i in max(0, start - winN/4)..<min(n, start + winN*3/4) {
                        let s = Double(rendered[j].l[i]*Float(gains[j][i]))
                        let s2 = Double(rendered[j].r[i]*Float(gains[j][i]))
                        e += s*s + s2*s2
                    }
                    guard e > 1e-9 else { continue }
                    let st = stems[j]
                    let pan = max(-1, min(1, st.azimuthDeg/60))
                    sumL += e*max(0, -pan); sumR += e*max(0, pan)
                    sumC += e*max(0, 1 - abs(pan))
                    sumSpread += e*st.spread; sumDiff += e*st.diffuse; totE += e
                }
                let wSum = max(1e-12, sumL + sumC + sumR)
                let frame = SpatialParameterFrame(timeSeconds: Double(start)/rate,
                    leftWeight: sumL/wSum, centerWeight: sumC/wSum, rightWeight: sumR/wSum,
                    spread: totE > 0 ? sumSpread/totE : 0.3, diffuseProbability: totE > 0 ? sumDiff/totE : 0.3,
                    confidence: min(1, totE/0.5))
                labels.append(SpatialParameterPredictor.targetVector(frame))
            }
            scenes.append((feats, labels, mixL, mixR))
        }
        return scenes
    }
}
