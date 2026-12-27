import Foundation

/// Decoded SimpleFreeFieldHRIR arrays, not a NetCDF/HDF5 file reader. All
/// indices below preserve the SOFA dimension order. Geometry is a strict,
/// listener-fixed subset; callers must not discard unsupported file metadata.
public struct SOFAHRIRReference: Sendable {
    public enum Coordinates: Sendable {
        case sphericalDegreesMetres   // azimuth, elevation, radius
        case cartesianMetres          // SOFA x-front, y-left, z-up
    }
    public enum Invalid: Error, Equatable {
        case metadata, dimensions, samples, geometry, duplicateDirection, query
    }
    public struct Response: Sendable {
        public let left: [Double]
        public let right: [Double]
        public let delaySamples: SIMD2<Double>
        private let materializedTapCount: Int

        fileprivate init(left: [Double], right: [Double], delaySamples: SIMD2<Double>, materializedTapCount: Int) {
            self.left = left; self.right = right; self.delaySamples = delaySamples
            self.materializedTapCount = materializedTapCount
        }

        /// Materialize explicit delay for the existing direct FIR engine.
        /// Linear fractional delay is a correctness reference, not an
        /// all-pass fractional delay design or production resampler.
        public func makeDirectionalHRIR(direction: SIMD3<Double>) -> DirectionalHRIR? {
            let count = materializedTapCount
            func shifted(_ taps: [Double], delay: Double) -> [Double] {
                let k = Int(delay), fraction = delay - Double(k)
                var out = Array(repeating: 0.0, count: count)
                for (i, x) in taps.enumerated() {
                    out[i + k] += (1 - fraction) * x
                    out[i + k + 1] += fraction * x
                }
                return out
            }
            return DirectionalHRIR(direction: direction, left: shifted(left, delay: delaySamples.x),
                                   right: shifted(right, delay: delaySamples.y))
        }
    }
    private struct Measurement: Sendable {
        let direction: SIMD3<Double>
        let response: Response
    }
    public let sampleRate: Double
    public let distanceMetres: Double
    public let measurementCount: Int
    public let license: String?
    private let measurements: [Measurement]
    private let materializedTapCount: Int

    /// Supports one measurement rate (I), source positions MC, IR MRN, and
    /// optional additional delays IR or MR in samples. Receiver geometry is
    /// one fixed cartesian pair with ears on opposite sides of the listener.
    /// Only an origin-centered, +X-forward/+Z-up listener and one radius are
    /// accepted. No extrapolation across distance or listener pose.
    public init(convention: String, dataType: String, license: String? = nil,
                coordinates: Coordinates, sourcePositions: [SIMD3<Double>],
                listenerPosition: SIMD3<Double>, listenerView: SIMD3<Double>, listenerUp: SIMD3<Double>,
                receiverPositions: [SIMD3<Double>], samplingRates: [Double], samplingRateUnits: String,
                ir: [[[Double]]], delaySamples: [[Double]]? = nil) throws {
        guard convention == "SimpleFreeFieldHRIR", dataType == "FIR",
              samplingRateUnits.lowercased() == "hertz" else { throw Invalid.metadata }
        guard let rate = samplingRates.first, samplingRates.count == 1,
              rate.isFinite, rate >= 8_000, rate <= 384_000 else { throw Invalid.samples }
        guard ir.count == sourcePositions.count, ir.count >= 2, ir.count <= 8192,
              let taps = ir.first?.first?.count, taps > 0, taps <= 32_768,
              ir.count <= 8_388_608 / (2 * taps),
              receiverPositions.count == 2 else { throw Invalid.dimensions }
        if let delaySamples {
            guard delaySamples.count == 1 || delaySamples.count == ir.count,
                  delaySamples.allSatisfy({ $0.count == 2 }) else { throw Invalid.dimensions }
            guard delaySamples.joined().allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= min(8192, rate * 0.1) })
            else { throw Invalid.samples }
        }
        guard listenerPosition == .zero, listenerView == SIMD3(1, 0, 0),
              listenerUp == SIMD3(0, 0, 1),
              receiverPositions.allSatisfy({ Self.finite($0) }),
              receiverPositions[0].y * receiverPositions[1].y < 0 else { throw Invalid.geometry }
        let left = receiverPositions[0].y > 0 ? 0 : 1
        let right = 1 - left
        let maxDelay = delaySamples?.joined().max() ?? 0
        // Pad all directions to one length for direct FIR interpolation tests.
        let materializedTapCount = taps + Int(ceil(maxDelay)) + 2
        var results: [Measurement] = []
        var radius = 0.0
        for i in ir.indices {
            guard ir[i].count == 2, ir[i].allSatisfy({ $0.count == taps }) else { throw Invalid.dimensions }
            guard ir[i].joined().allSatisfy(\.isFinite) else { throw Invalid.samples }
            let (direction, metres) = try Self.direction(sourcePositions[i], coordinates: coordinates)
            if i == 0 { radius = metres }
            guard abs(metres - radius) <= max(1e-6, radius * 0.001) else { throw Invalid.geometry }
            guard !results.contains(where: { Self.dot($0.direction, direction) > 1 - 1e-12 })
            else { throw Invalid.duplicateDirection }
            let delay = delaySamples.map { $0[$0.count == 1 ? 0 : i] } ?? [0, 0]
            results.append(Measurement(direction: direction,
                response: Response(left: ir[i][left], right: ir[i][right],
                                   delaySamples: SIMD2(delay[left], delay[right]),
                                   materializedTapCount: materializedTapCount)))
        }
        self.measurements = results
        self.materializedTapCount = materializedTapCount
        self.sampleRate = rate
        self.distanceMetres = radius
        self.measurementCount = ir.count
        self.license = license
    }

    /// Continuous (global inverse chord-distance⁴) reference interpolation.
    /// Explicit delays are interpolated independently from raw FIR taps.
    /// Embedded onset differences are NOT time/phase aligned.
    public func response(direction input: SIMD3<Double>,
                         maxAngularGapDegrees: Double = 45) throws -> Response {
        let norm = Self.length(input)
        guard norm.isFinite, norm > 0, maxAngularGapDegrees.isFinite,
              maxAngularGapDegrees > 0, maxAngularGapDegrees <= 180 else { throw Invalid.query }
        let direction = input / norm
        let dots = measurements.map { min(1, max(-1, Self.dot($0.direction, direction))) }
        guard let nearest = dots.indices.max(by: { dots[$0] < dots[$1] }),
              dots[nearest] + 1e-12 >= cos(maxAngularGapDegrees * .pi / 180)
        else { throw Invalid.query }
        if 1 - dots[nearest] <= 1e-12 { return measurements[nearest].response }
        let base = 1 - dots[nearest]
        let weights = dots.map { let ratio = base / (1 - $0); return ratio * ratio }
        let total = weights.reduce(0, +)
        let taps = measurements[0].response.left.count
        var l = Array(repeating: 0.0, count: taps), r = l
        var delay = SIMD2<Double>.zero
        for (j, measurement) in measurements.enumerated() {
            let weight = weights[j] / total
            let response = measurement.response
            delay += response.delaySamples * weight
            for k in 0..<taps {
                l[k] += response.left[k] * weight
                r[k] += response.right[k] * weight
            }
        }
        return Response(left: l, right: r, delaySamples: delay, materializedTapCount: materializedTapCount)
    }

    private static func direction(_ p: SIMD3<Double>, coordinates: Coordinates) throws -> (SIMD3<Double>, Double) {
        guard finite(p) else { throw Invalid.geometry }
        let sofa: SIMD3<Double>
        let distance: Double
        switch coordinates {
        case .sphericalDegreesMetres:
            guard (-90...90).contains(p.y), p.z > 0 else { throw Invalid.geometry }
            let az = p.x.truncatingRemainder(dividingBy: 360) * .pi / 180
            let el = p.y * .pi / 180
            sofa = SIMD3(cos(el) * cos(az), cos(el) * sin(az), sin(el))
            distance = p.z
        case .cartesianMetres:
            distance = length(p)
            guard distance.isFinite, distance > 0 else { throw Invalid.geometry }
            sofa = p / distance
        }
        return (SIMD3(-sofa.y, sofa.z, -sofa.x), distance)
    }
    private static func finite(_ p: SIMD3<Double>) -> Bool { p.x.isFinite && p.y.isFinite && p.z.isFinite }
    private static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x*b.x + a.y*b.y + a.z*b.z }
    private static func length(_ p: SIMD3<Double>) -> Double { hypot(hypot(p.x, p.y), p.z) }
}
