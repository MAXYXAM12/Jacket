import Foundation
@main enum LateSendBudgetChecks {
    static func main() {
        for rate in [44_100.0, 48_000, 88_200, 96_000] {
            var a = LateSendBudget(rate: rate), b = LateSendBudget(rate: rate)
            let silence = a.apply(0, 0)
            precondition(silence.0 == 0 && silence.1 == 0)
            var low = 0.0, lowOut = 0.0, high = 0.0, highOut = 0.0
            var treble = LateSendBudget(rate: rate)
            for i in 0..<Int(rate) {
                let bass = 0.6 * sin(2 * .pi * 315 * Double(i) / rate)
                let top = 0.6 * sin(2 * .pi * 8_000 * Double(i) / rate)
                let ab = a.apply(bass, bass * 0.85)
                let ba = b.apply(bass * 0.85, bass)
                precondition(ab.0 == ba.1 && ab.1 == ba.0)
                let hi = treble.apply(top, top).0
                if i > Int(rate * 0.5) {
                    low += bass * bass; lowOut += ab.0 * ab.0
                    high += top * top; highOut += hi * hi
                }
            }
            precondition((0.55...0.85).contains(lowOut / low))
            precondition((0.98...1.02).contains(highOut / high))
        }
        print("Late send: stereo symmetry and selective excitation attenuation at four rates passed")
    }
}
