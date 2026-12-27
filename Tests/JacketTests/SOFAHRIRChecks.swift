import Foundation
import JacketCore

func checkSOFAHRIRReference() throws {
    func fixture(_ positions: [SIMD3<Double>] = [SIMD3(30, 0, 1), SIMD3(-30, 0, 1)],
                 rate: [Double] = [48_000], delay: [[Double]] = [[0.5, 2], [2, 0.5]]) throws -> SOFAHRIRReference {
        try SOFAHRIRReference(convention: "SimpleFreeFieldHRIR", dataType: "FIR",
            coordinates: .sphericalDegreesMetres, sourcePositions: positions,
            listenerPosition: .zero, listenerView: SIMD3(1, 0, 0), listenerUp: SIMD3(0, 0, 1),
            receiverPositions: [SIMD3(0, -0.09, 0), SIMD3(0, 0.09, 0)],
            samplingRates: rate, samplingRateUnits: "hertz",
            ir: [[[0.4, 0], [1, 0]], [[1, 0], [0.4, 0]]], delaySamples: delay)
    }

    let data = try fixture()
    let left = try data.response(direction: SIMD3(-0.5, 0, -sqrt(0.75)))
    let right = try data.response(direction: SIMD3(0.5, 0, -sqrt(0.75)))
    try expect(left.left == right.right && left.right == right.left, "SOFA azimuth / ear mirror")
    try expect(left.delaySamples == SIMD2(2, 0.5), "SOFA delays follow normalized receiver order")
    let centre = try data.response(direction: SIMD3(0, 0, -1))
    try expect(abs(centre.left[0] - 0.7) < 1e-12 && centre.left == centre.right, "continuous symmetric centre")
    try expect(abs(centre.delaySamples.x - 1.25) < 1e-12 && centre.delaySamples.x == centre.delaySamples.y,
               "delays interpolate separately")
    let nearA = try data.response(direction: SIMD3(-0.0001, 0, -1))
    let nearB = try data.response(direction: SIMD3(0.0001, 0, -1))
    try expect(abs(nearA.left[0] - nearB.left[0]) < 0.002, "crossing an interpolation cell produces no jump")
    guard let fir = left.makeDirectionalHRIR(direction: SIMD3(-0.5, 0, -sqrt(0.75))),
          var conv = BinauralConvolver(sampleRate: data.sampleRate, dataset: [fir],
                                      initialDirection: SIMD3(-0.5, 0, -sqrt(0.75))) else {
        throw SOFAHRIRReference.Invalid.samples
    }
    let a = conv.process(1), b = conv.process(0), c = conv.process(0)
    try expect(a.left == 0 && b.left == 0 && c.left == 1 && a.right == 0.2 && b.right == 0.2,
               "materialized integer and fractional delays survive direct convolution")
    let unequal = try fixture(delay: [[0.5, 2], [4, 8]])
    let aKernel = try unequal.response(direction: SIMD3(-0.5, 0, -sqrt(0.75)))
    let bKernel = try unequal.response(direction: SIMD3(0.5, 0, -sqrt(0.75)))
    try expect(aKernel.makeDirectionalHRIR(direction: SIMD3(-0.5, 0, -sqrt(0.75)))?.left.count
               == bKernel.makeDirectionalHRIR(direction: SIMD3(0.5, 0, -sqrt(0.75)))?.left.count,
               "all materialized directions share one tap count")
    do { _ = try data.response(direction: SIMD3(0, 0, 1)); throw SOFAHRIRReference.Invalid.metadata }
    catch SOFAHRIRReference.Invalid.query {}
    do { _ = try fixture([SIMD3(30, 0, 1), SIMD3(390, 0, 1)]); throw SOFAHRIRReference.Invalid.metadata }
    catch SOFAHRIRReference.Invalid.duplicateDirection {}
    do { _ = try fixture([SIMD3(30, 0, 1), SIMD3(-30, 0, 2)]); throw SOFAHRIRReference.Invalid.metadata }
    catch SOFAHRIRReference.Invalid.geometry {}
    do { _ = try fixture(rate: [48_000, 44_100]); throw SOFAHRIRReference.Invalid.metadata }
    catch SOFAHRIRReference.Invalid.samples {}
    do { _ = try fixture(delay: [[0, .nan]]); throw SOFAHRIRReference.Invalid.metadata }
    catch SOFAHRIRReference.Invalid.samples {}
}
