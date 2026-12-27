import Foundation

@main enum HeadphoneCompensationChecks {
    static func main() throws {
        let n = 257, half = 32
        let one = [Double](repeating: 1, count: n)
        let zero = [Double](repeating: 0, count: n)
        let neutral = try HeadphoneCompensationReference.design(left: one, right: zero, target: one)
        precondition(neutral.delayFrames == half)
        for h in [neutral.left, neutral.right] {
            precondition(h.indices.allSatisfy { abs(h[$0] - ($0 == half ? 1 : 0)) < 1e-12 })
        }
        let l = one.indices.map { $0 < 80 ? 2.0 : ($0 < 150 ? 0.02 : 0.6) }
        let r = one.indices.map { $0 < 90 ? 0.2 : 1.5 }
        let result = try HeadphoneCompensationReference.design(left: l, right: r, target: one)
        precondition(result.left != result.right)
        for h in [result.left, result.right] {
            precondition(h == Array(h.reversed()))
            for i in 0...4096 {
                let omega = .pi * Double(i) / 4096
                let response = h.indices.reduce(0.0) { $0 + h[$1] * cos(omega * Double($1 - half)) }
                precondition(response >= pow(10, -8.0 / 20) - 1e-10)
                precondition(response <= pow(10, 4.0 / 20) + 1e-10)
            }
        }
        print("HpTF neutral/notch, stereo independence and bounded dense-grid response passed")
    }
}
