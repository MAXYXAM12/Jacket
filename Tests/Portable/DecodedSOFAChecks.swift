import Foundation

@main enum DecodedSOFAChecks {
    static func main() throws {
        let content = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let ref = try DecodedSOFAHRIR.read(content)
        precondition(ref.sampleRate == 48_000 && ref.measurementCount == 2)
        let direction = SIMD3<Double>(-0.5, 0, -sqrt(0.75))
        let row = try ref.response(direction: direction)
        precondition(row.delaySamples == SIMD2(2, 0.5))
        let fir = row.makeDirectionalHRIR(direction: direction)!
        var convolver = BinauralConvolver(sampleRate: ref.sampleRate, dataset: [fir], initialDirection: direction)!
        let first = convolver.process(1), second = convolver.process(0), third = convolver.process(0)
        precondition(first.right == 0.2 && second.right == 0.2 && third.left == 1)
        print("Binary SOFA -> metadata bridge -> mirrored Swift direct-FIR reference passed")
    }
}
