import Foundation

/// Experimental guard on the estimated residual, not a source classifier.
/// A signed complex direction vector preserves pan and interchannel phase.
public enum PrimaryAmbientConfidence {
    private static func ramp(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    private static func agreement(_ a: StereoCovariance, _ b: StereoCovariance) -> Double {
        guard a.trace > 1e-20, b.trace > 1e-20 else { return 0 }
        let x = a.normalized(), y = b.normalized()
        let dp = (x.ll - x.rr) * (y.ll - y.rr)
        let cp = 4 * (x.crossReal * y.crossReal + x.crossImag * y.crossImag)
        return max(0, min(1, (dp + cp) / max(a.contrast * b.contrast, 1e-10))) *
            ramp((min(a.contrast, b.contrast) - 0.2) / 0.65)
    }

    /// Residual transmission in [0,1]. Smooth 90→120 and 800→1050 Hz shoulders.
    public static func residualSend(hz: Double, long: StereoCovariance, short: StereoCovariance,
                                    lower: StereoCovariance, upper: StereoCovariance, onset: Double,
                                    foregroundConfidence: Double) -> Double {
        guard hz > 90, hz < 1050, short.trace > 1e-20 else { return 1 }
        let band = ramp((hz - 90) / 30) * ramp((1050 - hz) / 250)
        let temporal = agreement(short, long)
        let spectral = max(agreement(short, lower), agreement(short, upper))
        let pan = abs(short.ll - short.rr) / short.trace
        let direction = ramp((short.contrast - 0.55) / 0.43)
        let hardPan = ramp((pan - 0.72) / 0.24) * (0.65 + 0.35 * temporal)
        let coherent = direction * ramp((short.coherence - 0.55) / 0.40) *
            (0.30 + 0.40 * temporal + 0.30 * spectral)
        let sustained = direction * temporal * (0.48 + 0.30 * spectral)
        let transient = 0.78 * ramp(onset)
        // Mixed evidence is ambiguous, not certainly ambience. Truly low-rank
        // or clearly diffuse extremes do not trigger this additional penalty.
        let ambiguity = 0.22 * (1 - ramp(foregroundConfidence)) * 4 * direction * (1 - direction)
        let primary = max(short.centerWeight, hardPan, coherent, sustained, transient)
        return max(0, min(1, 1 - band * max(primary, ambiguity)))
    }

    /// Use the stricter of two residual ceilings. Applying both unchanged
    /// would suppress the same onset or centre twice.
    public static func incrementalSend(_ proposed: Double, kept: Double) -> Double {
        let remaining = 1 - min(1,max(0,kept))
        return remaining > 1e-12 ? min(1,max(0,proposed)/remaining) : 1
    }

    public static func preserve(input: SIMD4<Double>, primary: SIMD4<Double>, send: Double) -> SIMD4<Double> {
        send == 1 ? primary : input - (input - primary) * send
    }
}
