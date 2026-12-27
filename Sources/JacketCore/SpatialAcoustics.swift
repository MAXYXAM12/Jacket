import Foundation
import simd

/// World-space shoebox room reference. Each first-order ray specifies the
/// image source direction, path length, relative delay and scalar reflection.
public enum ImageSourceRoom {
    public struct Reflection: Equatable, Sendable {
        public let direction: SIMD3<Double>
        public let lengthMeters: Double
        public let relativeDelaySeconds: Double
        public let gain: Double
        public internal(set) var surface = ""
        public internal(set) var lowShelfDB = 0.0
        public internal(set) var highShelfDB = 0.0
        public internal(set) var order = 1
    }

    /// Room spans [0, dimensions] and source/listener must lie inside. Six
    /// amplitude reflection coefficients, ordered x−, x+, y−, y+, z−, z+.
    public static func firstOrder(dimensions: SIMD3<Double>, source: SIMD3<Double>,
                                  listener: SIMD3<Double>, reflection: [Double],
                                  speed: Double = 343) -> [Reflection] {
        guard reflection.count == 6, speed.isFinite, speed > 0,
              (0..<3).allSatisfy({ dimensions[$0].isFinite && dimensions[$0] > 0
                  && source[$0].isFinite && listener[$0].isFinite
                  && source[$0] >= 0 && source[$0] <= dimensions[$0]
                  && listener[$0] >= 0 && listener[$0] <= dimensions[$0] }) else { return [] }
        let direct = simd_length(source - listener)
        guard direct > 1e-6 else { return [] }
        var result: [Reflection] = []
        for axis in 0..<3 {
            for side in 0...1 {
                var image = source
                image[axis] = side == 0 ? -source[axis] : 2 * dimensions[axis] - source[axis]
                let vector = image - listener
                let distance = simd_length(vector)
                guard distance > 1e-6 else { continue }
                let coefficient = reflection[axis * 2 + side]
                guard coefficient.isFinite else { continue }
                result.append(Reflection(direction: vector / distance, lengthMeters: distance,
                    relativeDelaySeconds: max(0, distance - direct) / speed,
                    gain: min(max(coefficient, 0), 1) * direct / distance))
            }
        }
        return result
    }
}

/// Experimental eight-channel FDN with normalized Hadamard feedback. Each
/// output is a separately routable diffuse-field signal; no arbitrary HRTF
/// or spatial direction is baked into the network.
public struct DiffuseFDN {
    private var lines: [[Double]]
    private var indexes: [Int]
    private var dampState: [Double]
    private var feedback: [Double]
    private let damping: Double
    private let norm = 1 / sqrt(8.0)

    public init(sampleRate: Double, rt60: Double, dampingHz: Double) {
        precondition(sampleRate.isFinite && sampleRate > 0 && rt60.isFinite && rt60 > 0)
        let seconds = [0.0297, 0.0371, 0.0411, 0.0437, 0.0533, 0.0597, 0.0677, 0.0739]
        let lengths = seconds.map { max(1, Int(($0 * sampleRate).rounded())) }
        lines = lengths.map { [Double](repeating: 0, count: $0) }
        indexes = [Int](repeating: 0, count: 8)
        dampState = [Double](repeating: 0, count: 8)
        feedback = lengths.map { pow(10, -3 * Double($0) / (sampleRate * rt60)) }
        damping = exp(-2 * .pi * min(max(1, dampingHz), sampleRate * 0.45) / sampleRate)
    }

    /// Caller owns preallocated 8-element output and work buffers.
    public mutating func process(input: Double, output: inout [Double], work: inout [Double]) {
        precondition(output.count == 8 && work.count == 8)
        for i in 0..<8 {
            output[i] = lines[i][indexes[i]]
            dampState[i] = output[i] * (1 - damping) + dampState[i] * damping
            work[i] = dampState[i] * feedback[i]
        }
        for step in [1, 2, 4] {
            for base in stride(from: 0, to: 8, by: step * 2) {
                for i in base..<(base + step) {
                    let a = work[i], b = work[i + step]
                    work[i] = a + b; work[i + step] = a - b
                }
            }
        }
        for i in 0..<8 {
            let injection = (i % 2 == 0 ? input : -input) * norm
            lines[i][indexes[i]] = injection + work[i] * norm
            indexes[i] = (indexes[i] + 1) % lines[i].count
        }
    }
}

extension DiffuseFDN {
    /// Stereo injection, eight independent taps, normalized Hadamard feedback.
    /// A bilinear low/high split has orthogonal (quadrature) responses.
    /// Feedback gains g and their complementary sqrt(1-g*g) taps conserve
    /// integrated impulse energy across the two bands before the wet trim.
    public final class Multiband {
        private var lines:[[Double]]
        private var cursor=SIMD8<Int>(repeating:0)
        private var memory=SIMD8<Double>.zero
        private let lowGain,highGain,lowOut,highOut:SIMD8<Double>
        private let pole:Double
        private let norm=1/sqrt(8.0)
        private static let left=SIMD8<Double>(1,1,-1,-1,1,-1,1,-1)
        private static let right=SIMD8<Double>(1,-1,1,-1,-1,-1,1,1)
        // One delay per world-space direction, interleaved L/R. No feedback
        // from the HRTF renderer, the ambient bed or image sources.
        public static let angles=[-38.0,38,-82,82,-124,124,-160,160]
        public init(rate:Double,config:SpatialPrepConfig) {
            let scale=config.roomPreset.roomScale
            let rt=max(0.05,scale*config.lateRt60Seconds)
            let delays=[0.0297,0.0371,0.0437,0.0411,0.0597,0.0533,0.0677,0.0739]
            let ns=delays.map { max(3,Int(($0*rate*sqrt(scale)).rounded()) | 1) }
            lines=ns.map { [Double](repeating:0,count:$0) }
            let p=tan(Double.pi*min(rate*0.42,max(300,config.lateDampingHz))/rate)
            pole=p/(1+p)
            var a=SIMD8<Double>.zero,b=a,c=a,d=a
            let level=pow(10,config.lateLevelDb/20)
            for i in 0..<8 {
                let t=Double(ns[i])/rate
                a[i]=pow(10,-3*t/rt); b[i]=pow(10,-3*t/(rt*0.47))
                c[i]=sqrt(1-a[i]*a[i])*level
                d[i]=sqrt(1-b[i]*b[i])*level
            }
            lowGain=a; highGain=b; lowOut=c; highOut=d
        }
        public func sample(_ l:Double,_ r:Double)->SIMD8<Double> {
            var x=SIMD8<Double>.zero
            for i in 0..<8 { x[i]=lines[i][cursor[i]] }
            let delta=(x-memory)*pole
            let bass=memory+delta
            memory=bass+delta
            let treble=x-bass
            var v=bass*lowGain+treble*highGain
            for step in [1,2,4] {
                for j in 0..<4 {
                    let i=(j/step)*step*2+(j%step)
                    let a=v[i],b=v[i+step]
                    v[i]=a+b; v[i+step]=a-b
                }
            }
            let y=(v+Self.left*l+Self.right*r)*norm
            for i in 0..<8 {
                lines[i][cursor[i]]=y[i]
                cursor[i]+=1
                if cursor[i]==lines[i].count { cursor[i]=0 }
            }
            return bass*lowOut+treble*highOut
        }
    }
}
