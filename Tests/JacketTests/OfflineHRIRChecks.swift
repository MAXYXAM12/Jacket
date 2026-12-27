import Foundation
import JacketCore

func checkOfflineHRIRRenderer() throws {
    let data = try SOFAHRIRReference(convention: "SimpleFreeFieldHRIR", dataType: "FIR",
        coordinates: .sphericalDegreesMetres, sourcePositions: [SIMD3(30, 0, 1), SIMD3(-30, 0, 1)],
        listenerPosition: .zero, listenerView: SIMD3(1, 0, 0), listenerUp: SIMD3(0, 0, 1),
        receiverPositions: [SIMD3(0, 0.09, 0), SIMD3(0, -0.09, 0)],
        samplingRates: [48_000], samplingRateUnits: "hertz",
        ir: [[[1, 0], [0.25, 0]], [[0.25, 0], [1, 0]]], delaySamples: [[0, 1], [1, 0]])
    var renderer = try OfflineHRIRRenderer(dataset: data, left: SIMD3(-0.5, 0, -sqrt(0.75)),
                                          right: SIMD3(0.5, 0, -sqrt(0.75)), blockSize: 8)
    var drive = Array(repeating: 0.0, count: 8), zero = drive
    var outs = Array(repeating: zero, count: 4)
    drive[7] = 1
    try expect(renderer.process(left: drive, right: zero, outputs: &outs), "valid left block")
    try expect(abs(outs[0][7] - 1) < 1e-12 && outs[2].allSatisfy { abs($0) < 1e-12 },
               "left ipsilateral and silent right drive")
    try expect(renderer.process(left: zero, right: zero, outputs: &outs), "zero continuation")
    try expect(abs(outs[1][0] - 0.25) < 1e-12, "contralateral delay crosses the block boundary")
    zero[0] = 0.5
    try expect(renderer.process(left: drive, right: zero, outputs: &outs), "both drives")
    try expect(abs(outs[3][0] - 0.5) < 1e-12 && abs(outs[2][1] - 0.125) < 1e-12,
               "right drive splits to both ears")
}
