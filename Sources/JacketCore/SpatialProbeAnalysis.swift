import Accelerate
import Foundation

/// Digital transfer levels measured from a single impulse. No time-domain Hann
/// window: moving either ear's onset must leave its spectrum unchanged.
public struct ProbeSpectrum: Codable, Equatable, Sendable {
    public let centersHz: [Double]
    public let leftDb: [Double]
    public let rightDb: [Double]
    public let bandIldDb: [Double]
    public let gainDb: Double
    public let thresholdITDUs: Double?
    public static let edges = [200.0, 500, 1250, 3150, 8000]

    /// Coarse spectral feature only. Require a local minimum and recovery on
    /// both shoulders, so a monotonically falling treble cannot count as a dip.
    public func trebleDip(left: Bool) -> (hz: Double, depth: Double)? {
        let levels = left ? leftDb : rightDb
        guard levels.count == centersHz.count, levels.count >= 5 else { return nil }
        var best: (hz: Double, depth: Double)?
        for i in 2..<(levels.count-2) where (4000...14000).contains(centersHz[i]) {
            guard levels[i] < levels[i-1], levels[i] < levels[i+1], levels[i] > -150 else { continue }
            let depth = min(levels[i-2],levels[i+2]) - levels[i]
            if depth >= 1 && depth > (best?.depth ?? 0) { best = (centersHz[i],depth) }
        }
        return best
    }

    public static func measure(_ l: [Double], _ r: [Double], rate: Double, impulse: Double) -> ProbeSpectrum? {
        guard l.count == r.count, l.count > 8, l.count <= 1<<20, rate.isFinite, rate >= 8000, rate <= 192000,
              impulse.isFinite, impulse > 0, l.allSatisfy(\.isFinite), r.allSatisfy(\.isFinite) else { return nil }
        let power = SpatialSignalDSP.energy(l) + SpatialSignalDSP.energy(r)
        guard power > 1e-20, power.isFinite else { return nil }
        let n = 1 << Int(ceil(log2(Double(max(l.count, Int(rate / 5))))))
        let order = vDSP_Length(n.trailingZeroBitCount)
        guard let plan = vDSP_create_fftsetupD(order, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetupD(plan) }
        let centers = (-12...24).map { 1000 * pow(2.0, Double($0)/6) }.filter { $0 < rate/2 }
        let edge = pow(2.0, 1.0/12)
        func levels(_ input: [Double]) -> ([Double], [Double]) {
            var real = input + [Double](repeating: 0, count: n - input.count)
            var imag = [Double](repeating: 0, count: n)
            real.withUnsafeMutableBufferPointer { x in
                imag.withUnsafeMutableBufferPointer { y in
                    var z = DSPDoubleSplitComplex(realp: x.baseAddress!, imagp: y.baseAddress!)
                    vDSP_fft_zipD(plan, &z, 1, order, FFTDirection(FFT_FORWARD))
                }
            }
            func db(_ lo: Double, _ hi: Double) -> Double {
                let start = max(1, Int(ceil(lo * Double(n) / rate)))
                let end = min(n/2, Int(ceil(hi * Double(n) / rate)))
                guard end > start else { return -160 }
                var sum = 0.0
                for k in start..<end { sum += real[k]*real[k] + imag[k]*imag[k] }
                return 10*log10(max(1e-16, sum/Double(end-start)/(impulse*impulse)))
            }
            return (centers.map { db($0/edge, $0*edge) }, zip(edges, edges.dropFirst()).filter { $0.1 <= rate/2 }.map { db($0.0, $0.1) })
        }
        let left = levels(l), right = levels(r)
        return Self(centersHz: centers, leftDb: left.0, rightDb: right.0,
                    bandIldDb: zip(left.1, right.1).map(-), gainDb: 10*log10(power/(impulse*impulse)),
                    thresholdITDUs: SpatialSignalDSP.thresholdITDMicroseconds(l, r, sampleRate: rate))
    }
}

/// A sweep isolates geometry from the programme material, room and P/A.
public enum SpatialProbePlan {
    public static let rates = [44100.0, 48000, 88200, 96000]
    public static func angles(quick: Bool) -> [Double] {
        let front = stride(from: -90.0, through: 90, by: quick ? 15.0 : 5.0)
        return [-135, -120, -110] + Array(front) + [110, 120, 135]
    }

    public static func sweep(base: SpatialSettings, backend: SpatialBackend, rate: Double,
                             quick: Bool, yaw: Double) -> SpatialBasisScanJob {
        var points = Set(angles(quick: quick))
        let a = base.frontAngle
        points.formUnion([-a, a])
        points.formUnion(base.ambientAzimuths)
        if base.usesFiveDirections { points.formUnion([-a/2, a/2]) }
        let requests = points.sorted().map {
            SpatialBasisRequest(backend: backend, sampleRate: rate, azimuthDeg: $0, yawDeg: yaw)
        }
        return SpatialBasisScanJob(requests: requests, baseSettings: base)
    }

    /// Static control directions for world-fixed -30°, 0°, +30° sources.
    public static func yawControls(for request: SpatialBasisRequest) -> [SpatialBasisRequest] {
        let y = request.yawDeg
        guard y != 0, abs(y) <= 60 else { return [] }
        return [-30.0, 0, 30].map {
            SpatialBasisRequest(backend: request.backend, sampleRate: request.sampleRate,
                                azimuthDeg: $0-y, limiterEnabled: request.limiterEnabled)
        }
    }

    public static func pair(tangent: Bool, target: Double, alpha: Double) -> [Double] {
        let x = min(alpha, max(-alpha, target))
        let offset = tangent ? tan(x * .pi / 180) / tan(alpha * .pi / 180) : x/alpha
        return [(1-offset)/2, (1+offset)/2]
    }

    public static func three(target: Double, alpha: Double) -> [Double] {
        let x = max(-1, min(1, target/alpha))
        return [max(0, -x), max(0, x), 1-abs(x)]
    }

    /// Reject ambiguous crossings instead of extrapolating into rear points.
    public static func inverseFrontILD(_ ild: Double, points: [(az: Double, ild: Double)]) -> Double? {
        let front = points.filter { abs($0.az) <= 90 && $0.ild.isFinite }.sorted { $0.az < $1.az }
        guard front.count >= 2, ild.isFinite else { return nil }
        var estimate: Double?
        for (a,b) in zip(front,front.dropFirst()) where ild >= min(a.ild,b.ild) && ild <= max(a.ild,b.ild) {
            guard abs(b.ild-a.ild) > 1e-6 else { return nil }
            let az = a.az + (b.az-a.az)*(ild-a.ild)/(b.ild-a.ild)
            if let first = estimate, abs(first-az) > 1e-6 { return nil }
            estimate = az
        }
        return estimate
    }
}

extension SpatialBasisScanReport {
    /// Read-only, single-sweep import. Never apply a file to settings or use it
    /// as a trusted calibration. Bound data before allocating chart series.
    public static func readSweep(_ data: Data) throws -> SpatialBasisScanReport {
        let invalid = SpatialBasisProbeError.invalidParameter("方向报告格式、测点或测量条件不一致")
        guard data.count <= 2_097_152 else { throw invalid }
        let report = try JSONDecoder().decode(Self.self, from: data)
        guard report.schemaVersion == 2, report.spatialMixerAvailable,
              let first = report.samples.first, report.samples.count <= 256,
              report.errors.count <= 256, (report.yawControls?.count ?? 0) <= 3,
              SpatialProbePlan.rates.contains(first.request.sampleRate) else { throw invalid }
        let ref = first.context
        let controlRequests = SpatialProbePlan.yawControls(for:first.request)
        var previous = -Double.infinity
        var seen = Set<Double>()
        for (index, row) in (report.samples + (report.yawControls ?? [])).enumerated() {
            let r = row.request, c = row.context
            try r.validate()
            guard row.nonSilent, (0...1).contains(row.iacc), abs(row.ildDb) <= 400,
                  abs(row.itdMicroseconds ?? 0) <= 1100, !r.limiterEnabled, !c.limiterEnabled,
                  r.backend == first.request.backend, r.sampleRate == first.request.sampleRate,
                  r.impulseAmplitude == first.request.impulseAmplitude, c.osBuild == report.osBuild,
                  c.effectiveBackend == r.backend.rawValue, c.sampleRate == r.sampleRate,
                  c.route == r.route.rawValue, abs(c.placedAzimuthDeg-r.azimuthDeg) < 1e-9,
                  c.yawDeg == r.yawDeg, c.sideElevationMeters == ref.sideElevationMeters,
                  c.speakerRadiusMeters == ref.speakerRadiusMeters, c.sideDistanceFactor == ref.sideDistanceFactor,
                  c.distanceReferenceMeters == ref.distanceReferenceMeters, c.distanceRolloffFactor == ref.distanceRolloffFactor,
                  let s = row.spectrum, s.leftDb.count == 37, s.rightDb.count == 37, s.bandIldDb.count == 4,
                  abs(s.gainDb) < 400, (s.leftDb+s.rightDb+s.bandIldDb).allSatisfy({ abs($0) < 400 }),
                  s.centersHz.count == 37, s.centersHz.enumerated().allSatisfy({
                      abs($0.element - 1000*pow(2.0, Double($0.offset-12)/6)) < 0.01
                  }) else { throw invalid }
            if index < report.samples.count {
                guard r.azimuthDeg > previous, r.yawDeg == first.request.yawDeg else { throw invalid }
                previous = r.azimuthDeg
            } else {
                guard controlRequests.contains(r), seen.insert(r.azimuthDeg).inserted else { throw invalid }
            }
        }
        return report
    }
}
