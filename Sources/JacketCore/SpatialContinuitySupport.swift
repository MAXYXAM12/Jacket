import Accelerate
import Foundation

/// E3 Swift support: per-C++-STFT-frame spatial prior vectors for continuous
/// NMF/WPE refinement, and deterministic cross-window smoothed `B(f)` priors.
public enum SpatialPriorBuilder {
    /// Build `[L, C, R, diffuse]` weights (normalized per frame, length `t*4`)
    /// on the exact C++ `Refine.inc` STFT grid: `N = rate > 65000 ? 4096 : 2048`,
    /// `H = N/4`, `t = (frameCount + N - 1) / H`, frame start `m*H - N + H`.
    public static func make(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                            seedLeft: UnsafePointer<Float>? = nil, seedRight: UnsafePointer<Float>? = nil,
                            frameCount: Int, sampleRate: Double) -> [Float] {
        let n = sampleRate > 65_000 ? 4_096 : 2_048
        let h = n/4
        let expectedT = max(1, (frameCount + n - 1)/h)
        var out = [Float](repeating: 0.25, count: expectedT*4)
        guard frameCount > 0, let core = SpatialSTFTCore(sampleRate: sampleRate) else {
            for m in 0..<expectedT { out[m*4] = 0.3; out[m*4+1] = 0.3; out[m*4+2] = 0.3; out[m*4+3] = 0.1 }
            return out
        }
        // SpatialSTFTCore uses the same analysisSize and n/4 hop; verify alignment.
        guard core.fftSize == n, core.hopSize == h else { return out }
        let ws = core.makeWorkspace()
        let bins = n/2 + 1
        var pL = [Float](repeating: 0, count: frameCount), pR = [Float](repeating: 0, count: frameCount)
        var aL = [Float](repeating: 0, count: frameCount), aR = [Float](repeating: 0, count: frameCount)
        var counter = 0
        pL.withUnsafeMutableBufferPointer { pl in
            pR.withUnsafeMutableBufferPointer { pr in
                aL.withUnsafeMutableBufferPointer { al in
                    aR.withUnsafeMutableBufferPointer { ar in
                        _ = core.process(left: left, right: right, primaryLeft: pl.baseAddress!, primaryRight: pr.baseAddress!,
                                         ambientLeft: al.baseAddress!, ambientRight: ar.baseAddress!,
                                         frameCount: frameCount, workspace: ws) { m, _, w in
                            guard m < expectedT else { return false }
                            var wL = 0.0, wC = 0.0, wR = 0.0, wD = 0.0
                            for k in stride(from: 1, to: bins - 1, by: 2) {
                                let c = w.longCov[k]
                                let tr = c.trace
                                guard tr > 1e-18 else { continue }
                                let pan = (c.rr - c.ll)/tr // [-1, 1]
                                let coh = c.coherence
                                wL += max(0.03, -pan)*tr*0.5
                                wR += max(0.03, pan)*tr*0.5
                                wC += max(0.04, (1 - abs(pan))*coh)*tr
                                wD += (1 - coh)*tr*0.5
                            }
                            let sum = wL + wC + wR + wD
                            if sum > 1e-20 {
                                out[m*4] = Float(wL/sum); out[m*4+1] = Float(wC/sum)
                                out[m*4+2] = Float(wR/sum); out[m*4+3] = Float(wD/sum)
                            } else {
                                out[m*4] = 0.25; out[m*4+1] = 0.25; out[m*4+2] = 0.25; out[m*4+3] = 0.25
                            }
                            counter = m + 1
                            return true
                        }
                    }
                }
            }
        }
        if counter < expectedT {
            for m in counter..<expectedT {
                let src = max(0, counter - 1)
                for j in 0..<4 { out[m*4+j] = out[src*4+j] }
            }
        }
        return out
    }
}

/// Deterministic cross-window ambient prior smoother: `B_smooth(t, f)` is a
/// pure function of media time `t` and frequency bin `f` computed on a fixed
/// media-time block grid. It never depends on window grouping or which parallel
/// worker finished first.
public final class CrossWindowAmbientPrior {
    public let blockSeconds: Double
    private let blocks: [[StereoCovariance]]
    private let centers: [Double]
    private let blockSamples: Int
    public let bins: Int

    public var blockCount: Int { blocks.count }

    public init?(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int,
                 sampleRate: Double, blockSeconds: Double = 2.0, isCancelled: () -> Bool = { false }) {
        guard frameCount > 0, sampleRate > 0, blockSeconds > 0 else { return nil }
        self.blockSeconds = blockSeconds
        self.blockSamples = max(1, Int((blockSeconds*sampleRate).rounded()))
        self.bins = ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate)/2 + 1
        let margin = Int((0.35*sampleRate).rounded())
        let count = max(1, (frameCount + self.blockSamples - 1)/self.blockSamples)
        var collected: [[StereoCovariance]] = []
        var centerList: [Double] = []
        let binCount = bins
        let blockSamples = self.blockSamples
        for b in 0..<count {
            if isCancelled() { return nil }
            let lo = max(0, b*blockSamples - margin), hi = min(frameCount, (b + 1)*blockSamples + margin)
            guard hi - lo >= ModelPrimaryAmbientProcessor.analysisSize(sampleRate: sampleRate)/2 else { continue }
            autoreleasepool {
                guard let model = ModelPrimaryAmbientProcessor(sampleRate: sampleRate) else { return }
                // Use an isolated slice copy so segment analysis never touches neighbors.
                let n = hi - lo
                var segL = [Float](repeating: 0, count: n), segR = [Float](repeating: 0, count: n)
                for i in 0..<n { segL[i] = left[lo + i]; segR[i] = right[lo + i] }
                guard let shapes = segL.withUnsafeMutableBufferPointer({ sl in
                    segR.withUnsafeMutableBufferPointer({ sr in
                        model.learnedAmbientShapes(left: sl.baseAddress!, right: sr.baseAddress!,
                                                   frameCount: n, isCancelled: isCancelled)
                    })
                }), shapes.count == binCount else { return }
                collected.append(shapes)
                centerList.append(Double(lo + hi)/2/sampleRate)
            }
        }
        guard !collected.isEmpty else { return nil }
        self.blocks = collected
        self.centers = centerList
    }

    /// Anchor the grid to track time, but read only the bounded history and
    /// samples through this window. Results do not depend on decode batch size.
    public static func rollingShapes(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                                     window: Range<Int>, sampleRate: Double,
                                     isCancelled: () -> Bool = { false }) -> [StereoCovariance]? {
        guard !window.isEmpty, window.lowerBound >= 0, sampleRate > 0 else { return nil }
        let grid = max(1, Int((2 * sampleRate).rounded()))
        let origin = max(0, (window.lowerBound / grid - 2) * grid)
        guard let local = CrossWindowAmbientPrior(left: left + origin, right: right + origin,
            frameCount: window.upperBound - origin, sampleRate: sampleRate, isCancelled: isCancelled)
            else { return nil }
        let half = Double(window.count) / (2 * sampleRate)
        return local.shapes(atCenterSeconds: Double(window.lowerBound - origin) / sampleRate + half,
                            windowHalfWidthSeconds: half)
    }

    /// Smooth prior at a window's center time, with tent weights over nearby
    /// fixed-grid blocks; result normalized to trace 2 per bin.
    public func shapes(atCenterSeconds center: Double, windowHalfWidthSeconds: Double) -> [StereoCovariance] {
        var result = Array(repeating: StereoCovariance(ll: 0, rr: 0), count: bins)
        var totalW = 0.0
        let radius = max(blockSeconds, 2*windowHalfWidthSeconds + blockSeconds)
        for b in blocks.indices {
            let dist = abs(centers[b] - center)
            guard dist < radius else { continue }
            let u = 1 - dist/radius
            let w = u*u*(3 - 2*u)
            totalW += w
            let blk = blocks[b]
            for k in 0..<min(bins, blk.count) { result[k] = result[k] + blk[k]*w }
        }
        guard totalW > 1e-9 else { return center > centers[0] ? blocks[blocks.count - 1] : blocks[0] }
        for k in 0..<bins { result[k] = result[k].normalized(trace: 2) }
        return result
    }
}
