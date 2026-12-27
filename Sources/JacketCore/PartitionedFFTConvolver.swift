import Foundation

/// Experimental, portable mono FIR. One B-sample call in yields the same B
/// output samples as causal direct FIR (no extra sample offset). A caller must
/// collect a full block before invoking it; no variable-size transport implied.
/// Construct/reset off the audio callback. A single owner drives process/reset.
struct PartitionedFFTConvolver {
    private struct Bin {
        var re: Double = 0
        var im: Double = 0

        static func * (a: Self, b: Self) -> Self {
            Self(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re)
        }
    }

    let blockSize: Int
    let impulseLength: Int
    private let fftSize: Int
    private let storedBins: Int
    private let partitionCount: Int
    private let reversed: [Int]
    private let twiddles: [Bin]
    private let filter: [Bin]
    private var history: [Bin]
    private var scratch: [Bin]
    private var tail: [Double]
    private var head = 0

    /// Limits keep allocations bounded: at most two 32 MiB spectral arrays.
    init?(impulse: [Double], blockSize: Int) {
        guard (1...4096).contains(blockSize), blockSize.nonzeroBitCount == 1,
              (1...1_048_576).contains(impulse.count), impulse.allSatisfy({ $0.isFinite }) else {
            return nil
        }
        let n = blockSize * 2
        let partitions = (impulse.count + blockSize - 1) / blockSize
        let bits = n.trailingZeroBitCount
        let permutation = (0..<n).map { index -> Int in
            var x = index
            var result = 0
            for _ in 0..<bits {
                result = (result << 1) | (x & 1)
                x >>= 1
            }
            return result
        }
        let twiddles = (0..<(n / 2)).map { i -> Bin in
            let angle = -2 * Double.pi * Double(i) / Double(n)
            return Bin(re: cos(angle), im: sin(angle))
        }
        // Real input and IR spectra are conjugate-symmetric. Store and
        // multiply only DC through Nyquist, then reflect once before the IFFT.
        let storedBins = blockSize + 1
        var spectra = [Bin](repeating: Bin(), count: storedBins * partitions)
        var transform = [Bin](repeating: Bin(), count: n)
        for p in 0..<partitions {
            for j in 0..<n {
                let k = p * blockSize + j
                transform[j] = Bin(re: j < blockSize && k < impulse.count ? impulse[k] : 0)
            }
            Self.fft(&transform, permutation: permutation, twiddles: twiddles, inverse: false)
            guard transform.allSatisfy({ $0.re.isFinite && $0.im.isFinite }) else { return nil }
            for j in 0..<storedBins { spectra[p * storedBins + j] = transform[j] }
        }
        self.blockSize = blockSize
        impulseLength = impulse.count
        fftSize = n
        self.storedBins = storedBins
        partitionCount = partitions
        reversed = permutation
        self.twiddles = twiddles
        filter = spectra
        history = [Bin](repeating: Bin(), count: storedBins * partitions)
        scratch = transform
        tail = [Double](repeating: 0, count: blockSize)
    }

    /// Reject malformed calls without consuming a block or touching output.
    /// After zero padding any short last input, feed zero blocks to drain the
    /// remaining impulse response and truncate to inputLength+impulseLength-1.
    /// The caller owns the buffers. Reuse this value uniquely for scratch reuse.
    @discardableResult
    mutating func process(input: UnsafeBufferPointer<Double>,
                          output: UnsafeMutableBufferPointer<Double>) -> Bool {
        guard input.count == blockSize, output.count == blockSize,
              input.allSatisfy({ $0.isFinite }) else { return false }
        for j in 0..<blockSize {
            scratch[j] = Bin(re: input[j])
            scratch[blockSize + j] = Bin()
        }
        Self.fft(&scratch, permutation: reversed, twiddles: twiddles, inverse: false)
        for j in 0..<storedBins {
            history[head * storedBins + j] = scratch[j]
            scratch[j] = Bin()
        }
        var delayed = head
        for p in 0..<partitionCount {
            let h = p * storedBins
            let x = delayed * storedBins
            for j in 0..<storedBins {
                let product = filter[h + j] * history[x + j]
                scratch[j].re += product.re
                scratch[j].im += product.im
            }
            delayed = delayed == 0 ? partitionCount - 1 : delayed - 1
        }
        scratch[0].im = 0
        scratch[blockSize].im = 0
        for j in 1..<blockSize {
            scratch[fftSize - j] = Bin(re: scratch[j].re, im: -scratch[j].im)
        }
        Self.fft(&scratch, permutation: reversed, twiddles: twiddles, inverse: true)
        let scale = 1 / Double(fftSize)
        for j in 0..<blockSize {
            output[j] = scratch[j].re * scale + tail[j]
            tail[j] = scratch[blockSize + j].re * scale
        }
        head += 1
        if head == partitionCount { head = 0 }
        return true
    }

    mutating func reset() {
        for i in history.indices { history[i] = Bin() }
        for i in tail.indices { tail[i] = 0 }
        head = 0
    }

    private static func fft(_ bins: inout [Bin], permutation: [Int],
                            twiddles: [Bin], inverse: Bool) {
        for i in bins.indices where i < permutation[i] {
            bins.swapAt(i, permutation[i])
        }
        var width = 2
        while width <= bins.count {
            let half = width / 2
            let stride = bins.count / width
            var base = 0
            while base < bins.count {
                for j in 0..<half {
                    var w = twiddles[j * stride]
                    if inverse { w.im = -w.im }
                    let a = bins[base + j]
                    let b = bins[base + j + half] * w
                    bins[base + j] = Bin(re: a.re + b.re, im: a.im + b.im)
                    bins[base + j + half] = Bin(re: a.re - b.re, im: a.im - b.im)
                }
                base += width
            }
            width *= 2
        }
    }
}
