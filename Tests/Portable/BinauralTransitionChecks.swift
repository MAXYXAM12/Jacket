import Foundation

@main
struct BinauralTransitionChecks {
    static func direct(_ input: [Double], _ impulse: [Double], _ n: Int) -> Double {
        impulse.enumerated().reduce(0) {
            let (tap, gain) = $1
            return $0 + (n >= tap && n - tap < input.count ? input[n - tap] * gain : 0)
        }
    }

    static func main() throws {
        let b = 16, switchAt = 11, fade = 3
        let old = [0.8, -0.1, 0.25]
        let fresh = (0..<85).map { cos(Double($0) * 1.3) / Double(1 + $0) }
        let input = (0..<432).map { sin(Double($0) * 0.7) + 0.3 * cos(Double($0) * 1.9) }
        var engine = SwitchingPartitionedConvolver(impulse: old, blockSize: b, maximumImpulseLength: 85)!
        var maximum = 0.0
        for block in 0..<(input.count / b) {
            if block == switchAt {
                precondition(engine.beginSwitch(impulse: fresh, fadeBlocks: fade))
                precondition(!engine.beginSwitch(impulse: old, fadeBlocks: 1))
            }
            let offset = block * b
            let x = Array(input[offset..<(offset + b)])
            var y = Array(repeating: 0.0, count: b)
            precondition(x.withUnsafeBufferPointer { p in
                y.withUnsafeMutableBufferPointer { engine.process(input: p, output: $0) }
            })
            for j in 0..<b {
                let n = offset + j
                let t = min(1, max(0, Double(n - switchAt * b) / Double(fade * b - 1)))
                let w = 0.5 - 0.5 * cos(.pi * t)
                let a = direct(input, old, n), c = direct(input, fresh, n)
                maximum = max(maximum, abs(y[j] - (a + w * (c - a))))
            }
        }
        precondition(maximum < 1e-10 && !engine.isSwitching)
        precondition(engine.beginSwitch(impulse: old, fadeBlocks: 1))
        engine.reset()
        precondition(!engine.isSwitching)

        let ir = BinauralRoomKernelReference.StereoIR(left: [1, 0.5, 0.2], right: [0, 1, -0.3], sampleRate: 48_000)
        let dry = try BinauralRoomKernelReference.prepare(.dryHRIR(ir))
        precondition(!dry.includesRoom && dry.impulse.left == ir.left && dry.compensationDelayFrames == 0)
        let ones = [Double](repeating: 1, count: 65)
        let eq = try HeadphoneCompensationReference.design(left: ones.map { $0 * 0.8 }, right: ones, target: ones)
        let room = try BinauralRoomKernelReference.prepare(.measuredBRIR(ir), compensation: eq, compensationSampleRate: 48_000)
        precondition(room.includesRoom && room.compensationDelayFrames == eq.delayFrames)
        precondition(room.impulse.left.count == ir.left.count + eq.left.count - 1)
        let program = (0..<127).map { sin(Double($0) * 1.1) }
        for (ear, taps, combined) in [(ir.left, eq.left, room.impulse.left), (ir.right, eq.right, room.impulse.right)] {
            let staged = (0..<(program.count + ear.count - 1)).map { direct(program, ear, $0) }
            for n in 0..<(program.count + combined.count - 1) {
                precondition(abs(direct(program, combined, n) - direct(staged, taps, n)) < 1e-10)
            }
        }
        do {
            _ = try BinauralRoomKernelReference.prepare(.measuredBRIR(ir), compensation: eq, compensationSampleRate: 96_000)
            preconditionFailure("accepted wrong compensation grid")
        } catch BinauralRoomKernelReference.Invalid.sampleRate { }
        print("Binaural transition checks passed (max crossfade error \(maximum), BRIR/HpTF cascade parity)")
    }
}
