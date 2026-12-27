import Foundation
#if canImport(JacketCore)
import JacketCore
#endif

func checkRoomMetrics15() throws {
    enum Failure: Error { case invalid(String) }
    func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure.invalid(label) }
    }
    for rate in [1000.0, 44100, 48000, 88200, 96000] {
        let rt60 = 0.36
        let smooth = (0..<Int(rate * 0.72)).map { pow(10, -6 * Double($0) / (rate * rt60)) }
        func near(_ fit: Double?) -> Bool { fit.map { abs($0 - rt60) < 1e-4 } ?? false }
        try check(near(RoomDecayMeasurement.earlyDecay(smooth, sampleRate: rate)), "smooth EDT \(rate)")
        #if !canImport(JacketCore)
        let late = RoomDecayMeasurement.integrate(smooth, sampleRate: rate, design: rt60)
        try check(near(late?.rt60FromT20) && near(late?.rt60FromT30), "smooth T20/T30 \(rate)")
        #endif
    }
    let rate = 48000.0
    func edt(_ x: [Double]) -> Double? { RoomDecayMeasurement.earlyDecay(x, sampleRate: rate) }
    var sparse = Array(repeating: 0.0, count: 2400)
    sparse[0] = 1; sparse[600] = 0.5; sparse[1300] = 0.05
    let directOnly = (0..<2400).map { pow(10, -0.2 * Double($0)) }
    try check(edt([1, 0, 0]) == nil && edt(directOnly) == nil, "dry impulses have no room EDT")
    try check(edt(sparse) == nil, "stepped onset must not produce EDT")
    try check(edt([0, 0]) == nil && edt([1, .nan]) == nil && edt([1, -0.001]) == nil, "invalid energy")
    try check(RoomDecayMeasurement.earlyDecay(sparse, sampleRate: .infinity) == nil, "invalid sample rate")
    #if !canImport(JacketCore)
    let late = RoomDecayMeasurement.integrate(sparse, sampleRate: rate, design: 0.1)
    try check(late != nil && late?.rt60FromT20 == nil && late?.rt60FromT30 == nil, "plot survives invalid late fits")
    #endif
    var left = Array(repeating: 0.0, count: 64), right = left
    left[12] = 1; right[19] = 0.5
    let m = BinauralMetrics.measure(left: left, right: right, sampleRate: rate)
    try check(m?.iacc == 1 && m?.itdSeconds == 7 / rate &&
              abs((m?.ildDb ?? 0) - 20 * log10(2.0)) < 1e-10, "IACC, ILD, and ITD")
    let mirror = BinauralMetrics.measure(left: right, right: left, sampleRate: rate)
    try check(mirror?.iacc == m?.iacc && mirror?.itdSeconds == -7 / rate &&
              (mirror?.ildDb ?? 0) == -(m?.ildDb ?? 0), "mirrored side metrics")
    try check(BinauralMetrics.measure(left: [.infinity], right: [1], sampleRate: rate) == nil, "invalid impulse")
    try check(BinauralMetrics.drrDb(direct: [1], reverberant: [0.25]) ==
              20 * log10(4.0), "explicit aligned wet-to-dry ratio")
    print("PASS  0.15a room measurement: fit validity, scale, IACC/ILD/ITD mirror, DRR")
}
