// Jacket Next R7 power prior weights. Row-major Float32 LE, 14 → 24 → 12 → 1.
import Foundation

enum R9PriorWeights {
    static let values: [Double] = {
        let encoded = """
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
"""
        guard let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              bytes.count == 2804 else { return [] }
        return bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stride(from: 0, to: raw.count, by: 4).map {
                let u = raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self)
                return Double(Float(bitPattern: UInt32(littleEndian: u)))
            }
        }
    }()
}
