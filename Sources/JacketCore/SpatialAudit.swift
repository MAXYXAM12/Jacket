import AVFAudio
import Foundation

/// Reproducible, synthetic reference. Never opens the library or an audio input.
public struct SpatialAudit: Encodable, Sendable {
    public let path: String
    public let planes: [SignalProbe.Summary]
    public let bandsHz = [120, 250, 500, 800]
    public let residualRetention: [Double?]
    public let fiveDirectionEnergy: [Double]
    public let foldError: Double
    public let earlyArrivalsMs: [[Double]]
    public let scope = "Synthetic 48 kHz / pre-HRTF / window snapshots before overlap-add / no music guidance"
    public static func run(_ settings: SpatialSettings) throws -> Self {
        let rate = 48000.0, n = 96013
        let format = AudioPipeline.makeOutputFormat(targetSampleRate:rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(n)),
              let data = buffer.floatChannelData else { throw AudioPipelineError.invalidSource }
        buffer.frameLength = buffer.frameCapacity
        var state: UInt64 = 321
        func noise() -> Float {
            state = state &* 6364136223846793005 &+ 1
            return Float(Int32(truncatingIfNeeded:state>>32))/Float(Int32.max)*0.025
        }
        for i in 0..<n {
            let x = Double(i)*2*Double.pi/rate
            let mid = Float(0.16*sin(182*x) + 0.09*cos(602*x))
            let side = Float(0.09*sin(357*x))
            data[0][i] = mid + (i<n/2 ? side : 0) + noise()
            data[1][i] = mid + (i<n/2 ? 0 : side) + noise()
        }
        var probe = SignalProbe()
        let config = SpatialPrepConfig(settings:settings)
        guard config.layout == .adaptive, config.adaptiveAmbientBlend > 0 else { throw AudioPipelineError.invalidSource }
        let evidence = Evidence()
        guard let scene = SpatialPreprocessor.process(stereo:buffer,config:config,probe:{ name,fs,frames,signals in
            probe.append(name,rate:fs,frames:frames,channels:signals)
        }, evidence:evidence, isCancelled:{ Task.isCancelled }),
        let l = scene.buffers[0].floatChannelData?[0], let r = scene.buffers[1].floatChannelData?[0] else {
            throw AudioPipelineError.invalidSource
        }
        // For five active sources measure actual sends, otherwise simulate candidates.
        var energy = [Double](repeating:0,count:5), error = 0.0
        var ll = 0.0, rr = 0.0, lr = 0.0
        let alpha = -expm1(-1/(rate*0.025))
        for i in 0..<n {
            let a = Double(l[i]), b = Double(r[i])
            if scene.buffers.count == 5 {
                for (k,idx) in [0,3,2,4,1].enumerated() {
                    let sample = Double(scene.buffers[idx].floatChannelData![0][i])
                    energy[k] += sample*sample/Double(n)
                }
                continue
            }
            ll += alpha*(a*a-ll); rr += alpha*(b*b-rr); lr += alpha*(a*b-lr)
            let pan = (sqrt(rr)-sqrt(ll))/(sqrt(rr)+sqrt(ll)+1e-15)
            let coherence = max(0,lr)/sqrt(max(1e-24,ll*rr))
            let g = FiveDirectionPrimary.allocate(.init(a,b),pan:pan,confidence:min(1,coherence))
            for (k,value) in [g.farLeft,g.leftMid,g.center,g.rightMid,g.farRight].enumerated() {
                energy[k] += value*value/Double(n)
            }
            error = max(error,abs(a-g.stereo[0]),abs(b-g.stereo[1]))
        }
        if scene.buffers.count == 5 {
            var baseline = settings
            baseline.next.fiveDirections = false
            baseline.next.independentCenter = false
            guard let pair = SpatialPreprocessor.process(stereo:buffer,config:.init(settings:baseline),isCancelled:{Task.isCancelled}) else { throw AudioPipelineError.invalidSource }
            let x = pair.buffers.map { $0.floatChannelData![0] }
            let p = scene.buffers.map { $0.floatChannelData![0] }
            for i in 0..<n {
                let m = 0.5*Double(p[2][i]), u = Double(p[3][i]), v = Double(p[4][i])
                let a = Double(l[i])+m+0.75*u+0.25*v
                let b = Double(r[i])+m+0.25*u+0.75*v
                error = max(error,abs(a-Double(x[0][i])),abs(b-Double(x[1][i])))
            }
        }
        let arrivals = settings.usesRays ? (0..<scene.buffers.count).map { side in
            DirectionalRoom.paths(settings,side:side).map { $0.relativeDelaySeconds*1000 }
        } : []
        return .init(path:settings.signalPath,planes:probe.summaries,
            residualRetention:evidence.bands.map(\.retention),fiveDirectionEnergy:energy,foldError:error,
            earlyArrivalsMs:arrivals)
    }

    public final class Evidence {
        fileprivate var bands = Array(repeating:PrimaryAmbientEvidenceSummary(),count:3)
        // Analysis is explicitly serial for this opt-in probe.
        func add(_ hz: Double, _ proposed: SIMD4<Double>, _ send: Double) {
            guard hz >= 120 && hz < 800 else { return }
            bands[hz < 250 ? 0 : hz < 500 ? 1 : 2].append(proposed:proposed,send:send)
        }
    }
}
