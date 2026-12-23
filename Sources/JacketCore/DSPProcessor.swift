import Accelerate
import AVFoundation
import Foundation

/// Peak analysis and optional final gain management.
///
/// The recommended chain is: decode → DSP → resample → peak detection →
/// optional static gain → single Float32 conversion → Core Audio. Analysis
/// therefore works on Float64 samples that have already passed through every
/// DSP stage, and a limiter is never inserted by default.
public enum DSPProcessor {
    /// Measurement only. `preGainDb` is the *recommended* headroom-based
    /// attenuation; no sample is modified here.
    public static func analyze(
        channels: [[Double]],
        sampleRate: Double = 48_000,
        ceilingDb: Double = -1.0,
        waveformBins: Int = 512
    ) -> AudioAnalysis {
        guard let first = channels.first, !first.isEmpty else { return AudioAnalysis() }
        var analyzer = StreamAnalyzer(
            sampleRate: sampleRate,
            totalFrames: first.count,
            channelCount: channels.count,
            waveformBins: waveformBins,
            ceilingDb: ceilingDb
        )
        analyzer.append(channels)
        return analyzer.finish()
    }

    /// Incremental version of `analyze`. The pipeline feeds it block by block
    /// so no whole-track Float64 array (and no second copy for analysis) is
    /// ever resident.
    public struct StreamAnalyzer {
        private let sampleRate: Double
        private let totalFrames: Int
        private let binCount: Int
        private let ceilingDb: Double

        private var processedFrames = 0
        private var samplePeak = 0.0
        private var sumSquares = 0.0
        private var bins: [Double]
        private var truePeakMeters: [TruePeakMeter]
        private var loudness: LoudnessMeter.Meter

        public init(
            sampleRate: Double,
            totalFrames: Int,
            channelCount: Int,
            waveformBins: Int = 512,
            ceilingDb: Double = -1.0
        ) {
            self.sampleRate = sampleRate
            self.totalFrames = max(1, totalFrames)
            self.binCount = max(1, waveformBins)
            self.ceilingDb = ceilingDb
            self.bins = [Double](repeating: 0, count: max(1, waveformBins))
            self.truePeakMeters = (0..<max(1, channelCount)).map { _ in TruePeakMeter() }
            self.loudness = LoudnessMeter.Meter(
                channelCount: max(1, channelCount),
                sampleRate: sampleRate,
                frameCount: max(1, totalFrames)
            )
        }

        public mutating func append(_ channels: [[Double]]) {
            guard let first = channels.first, !first.isEmpty,
                  channels.count == truePeakMeters.count,
                  channels.allSatisfy({ $0.count == first.count }) else { return }
            let frameCount = first.count
            let startGlobal = processedFrames
            let endGlobal = startGlobal + frameCount
            for channel in channels.indices {
                let samples = channels[channel]
                samples.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }

                    var peak = 0.0
                    vDSP_maxmgvD(base, 1, &peak, vDSP_Length(frameCount))
                    samplePeak = max(samplePeak, peak)

                    var sum = 0.0
                    vDSP_svesqD(base, 1, &sum, vDSP_Length(frameCount))
                    sumSquares += sum

                    // Update only the waveform bins this block touches.
                    var bin = min(binCount - 1, startGlobal * binCount / totalFrames)
                    while bin < binCount {
                        let binStart = (bin * totalFrames + binCount - 1) / binCount
                        let binEnd = ((bin + 1) * totalFrames + binCount - 1) / binCount
                        let from = max(startGlobal, binStart)
                        let to = min(endGlobal, binEnd)
                        if from < to {
                            var binPeak = 0.0
                            vDSP_maxmgvD(
                                base.advanced(by: from - startGlobal),
                                1,
                                &binPeak,
                                vDSP_Length(to - from)
                            )
                            if binPeak > bins[bin] { bins[bin] = binPeak }
                        }
                        if binEnd >= endGlobal { break }
                        bin += 1
                    }

                    truePeakMeters[channel].append(buffer)
                }
            }
            processedFrames = endGlobal
            loudness.process(channels)
        }

        public func finish() -> AudioAnalysis {
            guard processedFrames > 0 else { return AudioAnalysis() }
            let meanSquare = sumSquares / Double(processedFrames * max(1, truePeakMeters.count))
            let rms = sqrt(meanSquare)
            let samplePeakDb = DSPProcessor.decibels(samplePeak)
            let truePeak = max(samplePeak, truePeakMeters.map { $0.finishedPeak() }.max() ?? 0)
            let truePeakDb = DSPProcessor.decibels(truePeak)
            let rmsDb = DSPProcessor.decibels(rms)
            let ceiling = pow(10.0, ceilingDb / 20.0)
            let recommended = truePeak > ceiling && truePeak > 0
                ? DSPProcessor.decibels(ceiling / truePeak)
                : 0
            return AudioAnalysis(
                samplePeakDb: samplePeakDb,
                truePeakDb: truePeakDb,
                rmsDb: rmsDb,
                loudnessLufs: loudness.integratedLufs(),
                crestDb: samplePeakDb.isFinite && rmsDb.isFinite ? samplePeakDb - rmsDb : 0,
                preGainDb: recommended,
                gainAppliedDb: 0,
                waveform: bins.map { Float(min(1, $0)) }
            )
        }
    }

    /// Applies one static gain to the whole track, in Float64, before the
    /// Float32 conversion. This is not a limiter: no dynamic-range processing,
    /// no clipping, no envelope follower.
    public static func applyGain(_ channels: inout [[Double]], gainDb: Double) {
        guard gainDb < -0.0001 else { return }
        let gain = pow(10.0, gainDb / 20.0)
        for channel in channels.indices {
            channels[channel].withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for frame in 0..<buffer.count {
                    base[frame] *= gain
                }
            }
        }
    }

    /// Compatibility path for the checks: analyse a Float32 buffer, apply the
    /// optional static gain in Float64, and write the result back.
    public static func process(
        buffer: AVAudioPCMBuffer,
        peakProtection: Bool,
        ceilingDb: Double = -1.0,
        waveformBins: Int = 512
    ) -> AudioAnalysis {
        guard let channelData = buffer.floatChannelData else { return AudioAnalysis() }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return AudioAnalysis() }

        var channels = (0..<channelCount).map { channel in
            (0..<frameCount).map { Double(channelData[channel][$0]) }
        }
        var analysis = analyze(
            channels: channels,
            sampleRate: buffer.format.sampleRate,
            ceilingDb: ceilingDb,
            waveformBins: waveformBins
        )
        if peakProtection, analysis.preGainDb < -0.0001 {
            applyGain(&channels, gainDb: analysis.preGainDb)
            for channel in 0..<channelCount {
                for frame in 0..<frameCount {
                    channelData[channel][frame] = Float(channels[channel][frame])
                }
            }
            analysis.gainAppliedDb = analysis.preGainDb
        }
        return analysis
    }

    public static func decibels(_ linear: Double) -> Double {
        linear > 0 ? 20 * log10(linear) : -.infinity
    }
}
