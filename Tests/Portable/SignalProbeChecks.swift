@main enum SignalProbeChecks {
    static func main() {
        let l: [Float] = [0.0, 0.25, -0.5, 0.25, .nan]
        let r = l.map { -$0 }
        var probe = SignalProbe()
        l.withUnsafeBufferPointer { a in
            r.withUnsafeBufferPointer { b in
                probe.append("synthetic", rate: 48000, frames: 1..<5,
                             channels: [a.baseAddress!, b.baseAddress!])
            }
        }
        let row = probe.summaries[0]
        precondition(row.frames == 4)
        precondition(row.channels[0].peak == 0.5 && row.channels[0].invalidSamples == 1)
        precondition(row.channels[0].meanSquare == 0.09375)
        precondition(row.stereoCorrelation == -1)
        precondition(row.channels[0].approximateBandMeanSquares.count == 4)
        print("Signal-probe plane, spans, energy, invalid values and correlation passed")
    }
}
