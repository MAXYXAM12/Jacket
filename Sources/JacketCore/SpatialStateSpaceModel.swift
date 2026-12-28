import Foundation

/// Subband state-space prior (E7 / R-E): one shared three-state model
///   x0: tanh(x0)       -> stereo balance / direction proxy in (-1, 1)
///   x1: (tanh(x1)+1)/2 -> cross-channel coherence in (0, 1)
///   x2: logistic(x2)   -> ambient power share in (0, 1)
/// drives both the causal online filter and the fixed-lag / full-track
/// Rauch–Tung–Striebel smoother. The latent model (state transition, process
/// noise with transient Q boost, observation noise) is identical across all
/// three modes; only the available observation horizon differs.
public struct SpatialStateSpaceModel: Sendable, Equatable {
    public struct Observation: Sendable, Equatable {
        public var balance: Double
        public var coherence: Double
        public var ambientShare: Double
        public var onset: Double
        public init(balance: Double, coherence: Double, ambientShare: Double, onset: Double = 0) {
            self.balance = balance.isFinite ? min(1, max(-1, balance)) : 0
            self.coherence = coherence.isFinite ? min(1, max(0, coherence)) : 0
            self.ambientShare = ambientShare.isFinite ? min(1, max(0, ambientShare)) : 0.3
            self.onset = onset.isFinite ? min(1, max(0, onset)) : 0
        }
    }

    public struct Estimate: Sendable, Equatable {
        public var balance: Double
        public var coherence: Double
        public var ambientShare: Double
        public init(balance: Double, coherence: Double, ambientShare: Double) {
            self.balance = balance; self.coherence = coherence; self.ambientShare = ambientShare
        }
    }

    public struct Trajectory: Sendable, Equatable {
        public var estimates: [Estimate]
        /// Algorithmic lookahead delay in milliseconds: 0 for pure causal EKF,
        /// `lookaheadMs` for fixed-lag smoother. The estimate for frame `t`
        /// depends only on observations up to `t + L_steps`, a deterministic
        /// function of media time rather than machine speed.
        public var lookaheadMilliseconds: Double
    }

    public var processNoise: [Double]
    public var measurementNoise: [Double]
    public var transientQBoost: Double

    public init(processNoise: [Double] = [0.002, 0.003, 0.004],
                measurementNoise: [Double] = [0.04, 0.03, 0.05],
                transientQBoost: Double = 5.0) {
        self.processNoise = processNoise
        self.measurementNoise = measurementNoise
        self.transientQBoost = transientQBoost
    }

    private static func logistic(_ z: Double) -> Double {
        1/(1 + exp(-min(30, max(-30, z))))
    }

    private func observation(_ x: SIMD3<Double>, _ channel: Int) -> (value: Double, derivative: Double) {
        switch channel {
        case 0:
            let t = tanh(x.x)
            return (t, max(1e-4, 1 - t*t))
        case 1:
            let t = tanh(x.y)
            return ((t + 1)*0.5, max(1e-4, 0.5*(1 - t*t)))
        default:
            let s = Self.logistic(x.z)
            return (s, max(1e-4, s*(1 - s)))
        }
    }

    private func zValue(_ o: Observation, _ channel: Int) -> Double {
        switch channel {
        case 0: return o.balance
        case 1: return o.coherence
        default: return o.ambientShare
        }
    }

    private func initState(_ o: Observation) -> (SIMD3<Double>, [Double]) {
        let t0 = min(0.95, max(-0.95, o.balance))
        let c1 = min(0.97, max(0.03, o.coherence))*2 - 1
        let a = min(0.98, max(0.02, o.ambientShare))
        return (SIMD3(atanh(t0), atanh(c1), log(a/(1 - a))), [0.1, 0.1, 0.1])
    }

    private static let transition: Double = 0.9995

    private func predict(_ x: SIMD3<Double>, _ p: [Double], onset: Double)
        -> (SIMD3<Double>, [Double]) {
        let f = Self.transition
        let qScale = 1 + transientQBoost * min(1, max(0, onset))
        let xn = SIMD3(x.x*f, x.y*f, x.z*f)
        var pn = [Double](repeating: 0, count: 3)
        for i in 0..<3 { pn[i] = f*f*p[i] + processNoise[i]*qScale }
        return (xn, pn)
    }

    private func update(_ x: SIMD3<Double>, _ p: [Double], _ o: Observation)
        -> (SIMD3<Double>, [Double]) {
        var xn = x, pn = p
        for ch in 0..<3 {
            let (h, dh) = observation(xn, ch)
            let s = dh*dh*pn[ch] + measurementNoise[ch]
            guard s > 1e-12 else { continue }
            let k = pn[ch]*dh/s
            let innov = zValue(o, ch) - h
            switch ch {
            case 0: xn.x += k*innov
            case 1: xn.y += k*innov
            default: xn.z += k*innov
            }
            pn[ch] = max(1e-7, (1 - k*dh)*pn[ch])
        }
        return (xn, pn)
    }

    private func estimate(_ x: SIMD3<Double>) -> Estimate {
        Estimate(balance: tanh(x.x), coherence: (tanh(x.y) + 1)*0.5, ambientShare: Self.logistic(x.z))
    }

    /// Pure causal EKF: output at `t` uses only observations `0...t`.
    public func onlineFilter(observations: [Observation]) -> Trajectory {
        guard let first = observations.first else { return Trajectory(estimates: [], lookaheadMilliseconds: 0) }
        var (x, p) = initState(first)
        var out = [Estimate](); out.reserveCapacity(observations.count)
        for o in observations {
            let pr = predict(x, p, onset: o.onset)
            let up = update(pr.0, pr.1, o)
            x = up.0; p = up.1
            out.append(estimate(x))
        }
        return Trajectory(estimates: out, lookaheadMilliseconds: 0)
    }

    /// Fixed-lag smoother: the estimate at frame `t` is the RTS-smoothed state
    /// conditioned on `0...(t + steps)`, where
    /// `steps = round(lookaheadMs / 1000 / hopSeconds)`. Its end-to-end
    /// algorithmic latency is exactly `steps * hopSeconds` (never load-dependent).
    public func fixedLagFilter(observations: [Observation], hopSeconds: Double,
                               lookaheadMs: Double) -> Trajectory {
        guard !observations.isEmpty else { return Trajectory(estimates: [], lookaheadMilliseconds: 0) }
        let steps = max(0, Int((max(0, lookaheadMs)/1000.0/max(1e-6, hopSeconds)).rounded()))
        let actualLookahead = Double(steps)*max(0, hopSeconds)*1000
        let n = observations.count
        var fx = [SIMD3<Double>](repeating: .zero, count: n), fp = [[Double]](repeating: [], count: n)
        var px = fx, pp = fp
        var (x, p) = initState(observations[0])
        for i in 0..<n {
            let pr = predict(x, p, onset: observations[i].onset)
            px[i] = pr.0; pp[i] = pr.1
            let up = update(pr.0, pr.1, observations[i])
            x = up.0; p = up.1
            fx[i] = x; fp[i] = p
        }
        var out = [Estimate](); out.reserveCapacity(n)
        for t in 0..<n {
            let end = min(n - 1, t + steps)
            var cur = fx[end]
            if end > t {
                for k in stride(from: end - 1, through: t, by: -1) {
                    var nx = fx[k]
                    for c in 0..<3 {
                        let gain = (fp[k][c]*Self.transition)/max(1e-9, pp[k+1][c])
                        nx[c] += gain*(cur[c] - px[k+1][c])
                    }
                    cur = nx
                }
            }
            out.append(estimate(cur))
        }
        return Trajectory(estimates: out, lookaheadMilliseconds: actualLookahead)
    }

    /// Full-track forward Kalman + backward RTS smoother (same model equations).
    public func offlineSmooth(observations: [Observation]) -> Trajectory {
        guard !observations.isEmpty else { return Trajectory(estimates: [], lookaheadMilliseconds: 0) }
        let n = observations.count
        var fx = [SIMD3<Double>](repeating: .zero, count: n), fp = [[Double]](repeating: [], count: n)
        var px = fx, pp = fp
        var (x, p) = initState(observations[0])
        for i in 0..<n {
            let pr = predict(x, p, onset: observations[i].onset)
            px[i] = pr.0; pp[i] = pr.1
            let up = update(pr.0, pr.1, observations[i])
            x = up.0; p = up.1
            fx[i] = x; fp[i] = p
        }
        var sx = fx
        for k in stride(from: n - 2, through: 0, by: -1) {
            var nx = fx[k]
            for c in 0..<3 {
                let gain = (fp[k][c]*Self.transition)/max(1e-9, pp[k+1][c])
                nx[c] += gain*(sx[k+1][c] - px[k+1][c])
            }
            sx[k] = nx
        }
        return Trajectory(estimates: sx.map(estimate), lookaheadMilliseconds: 0)
    }
}
