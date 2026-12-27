import Foundation

/// A backend-independent HRIR representation. No dataset is bundled.
/// Importers must preserve measurement sample rate, explicit delays and the
/// coordinate convention rather than guessing SOFA metadata.
public struct DirectionalHRIR: Sendable {
    public let direction: SIMD3<Double>
    public let left: [Double]
    public let right: [Double]
    public init?(direction: SIMD3<Double>, left: [Double], right: [Double]) {
        let length = hrirLength(direction)
        guard length.isFinite, length > 0, !left.isEmpty, left.count == right.count,
              left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite) else { return nil }
        self.direction = direction / length
        self.left = left; self.right = right
    }
}

/// Explicit HRIR reference engine for validating delay, ILD and convolution
/// against the Apple backend. Direct FIR is deliberately a correctness
/// reference; long BRIRs need a partitioned FFT production backend.
public struct BinauralConvolver {
    public let sampleRate: Double
    private let dataset: [DirectionalHRIR]
    private var active: DirectionalHRIR
    private var previous: DirectionalHRIR?
    private var fadeRemaining = 0
    private var fadeLength = 0
    private var history: [Double]
    private var index = 0

    public init?(sampleRate: Double, dataset: [DirectionalHRIR],
                 initialDirection: SIMD3<Double>) {
        guard sampleRate.isFinite, sampleRate > 0, hrirLength(initialDirection).isFinite,
              hrirLength(initialDirection) > 0, let first = dataset.first,
              dataset.allSatisfy({ $0.left.count == first.left.count }) else { return nil }
        self.sampleRate = sampleRate
        self.dataset = dataset
        active = dataset.max(by: { hrirDot($0.direction, initialDirection) < hrirDot($1.direction, initialDirection) }) ?? first
        history = [Double](repeating: 0, count: first.left.count)
    }

    public mutating func select(direction: SIMD3<Double>, fadeSamples: Int = 128) {
        guard hrirLength(direction).isFinite, hrirLength(direction) > 0,
              fadeRemaining == 0,
              let next = dataset.max(by: { hrirDot($0.direction, direction) < hrirDot($1.direction, direction) }),
              next.direction != active.direction else { return }
        if fadeSamples > 0 {
            previous = active
            fadeLength = fadeSamples
            fadeRemaining = fadeSamples
        } else { previous = nil; fadeRemaining = 0 }
        active = next
    }

    public mutating func process(_ sample: Double) -> (left: Double, right: Double) {
        history[index] = sample
        var left = 0.0, right = 0.0, oldL = 0.0, oldR = 0.0
        let count = history.count
        for k in 0..<count {
            let x = history[(index + count - k) % count]
            left += x * active.left[k]; right += x * active.right[k]
            if let previous {
                oldL += x * previous.left[k]; oldR += x * previous.right[k]
            }
        }
        index = (index + 1) % count
        if previous != nil && fadeRemaining > 0 {
            let blend = Double(fadeLength - fadeRemaining + 1) / Double(fadeLength)
            left = oldL * (1 - blend) + left * blend
            right = oldR * (1 - blend) + right * blend
            fadeRemaining -= 1
            if fadeRemaining == 0 { previous = nil }
        }
        return (left, right)
    }
}


private func hrirLength(_ value: SIMD3<Double>) -> Double {
    hypot(hypot(value.x, value.y), value.z)
}

private func hrirDot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
    a.x * b.x + a.y * b.y + a.z * b.z
}
