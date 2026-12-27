// Run via Scripts/check-partitioned-fft.sh on Linux or macOS.
import Foundation

@main
struct PartitionedFFTChecks {
    static func direct(_ input: [Double], _ impulse: [Double]) -> [Double] {
        var result = [Double](repeating: 0, count: input.count + impulse.count - 1)
        for i in input.indices {
            for j in impulse.indices { result[i + j] += input[i] * impulse[j] }
        }
        return result
    }

    static func stream(_ input: [Double], engine: inout PartitionedFFTConvolver) -> [Double] {
        let length = input.count + engine.impulseLength - 1
        let size = engine.blockSize
        var output: [Double] = []
        var target = [Double](repeating: .nan, count: size)
        for start in stride(from: 0, to: length, by: size) {
            let block = (start..<(start + size)).map { $0 < input.count ? input[$0] : 0 }
            precondition(block.withUnsafeBufferPointer { read in
                target.withUnsafeMutableBufferPointer { engine.process(input: read, output: $0) }
            })
            output += target
        }
        return Array(output.prefix(length))
    }

    static func main() {
        var seed: UInt64 = 42
        func random(_ count: Int) -> [Double] {
            (0..<count).map { _ in
                seed = seed &* 6364136223846793005 &+ 1
                return Double(seed >> 32) / 2147483648 - 1
            }
        }
        func check(_ input: [Double], _ impulse: [Double], _ size: Int) {
            var engine = PartitionedFFTConvolver(impulse: impulse, blockSize: size)!
            let expected = direct(input, impulse)
            let actual = stream(input, engine: &engine)
            let maximum = zip(actual, expected).map { abs($0 - $1) }.max()!
            precondition(maximum < 1e-10, "block \(size), impulse \(impulse.count): \(maximum)")
            engine.reset()
            var badOutput = [Double](repeating: 7, count: size)
            let rejected = [Double](repeating: .nan, count: size).withUnsafeBufferPointer { read in
                badOutput.withUnsafeMutableBufferPointer { engine.process(input: read, output: $0) }
            }
            precondition(!rejected && badOutput.allSatisfy { $0 == 7 })
            precondition(stream(input, engine: &engine) == actual)
        }

        for b in [1, 2, 8, 64, 256, 1024] {
            for taps in Set([1, max(1, b - 1), b, b + 1, 3 * b + 5]) {
                check(random(3 * b + 7), random(taps), b)
            }
            var delayed = [Double](repeating: 0, count: 3 * b + 1)
            delayed[b] = 1
            delayed[3 * b] = -0.5
            check([1], delayed, b)
            check([0, 0, 0], delayed, b)
        }
        precondition(PartitionedFFTConvolver(impulse: [], blockSize: 64) == nil)
        precondition(PartitionedFFTConvolver(impulse: [1], blockSize: 63) == nil)
        precondition(PartitionedFFTConvolver(impulse: [Double.infinity], blockSize: 64) == nil)
        var engine = PartitionedFFTConvolver(impulse: [1, 0.5], blockSize: 4)!
        var short = [8.0, 8, 8]
        precondition(![1.0, 2, 3, 4].withUnsafeBufferPointer { read in
            short.withUnsafeMutableBufferPointer { engine.process(input: read, output: $0) }
        })
        precondition(short == [8, 8, 8])
        precondition(stream([1], engine: &engine) == [1, 0.5])
        print("Partitioned FFT: direct reference, fixed blocks, tail, reset and input validation passed")
    }
}
