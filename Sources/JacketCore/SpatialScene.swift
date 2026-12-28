import Foundation
import AVFAudio

public enum SpatialScene {
    public static func reflections(_ s: SpatialSettings, side: Int) -> [ImageSourceRoom.Reflection] {
        if s.usesCalibratedRoom { return DirectionalRoom.paths(s, side:side) }
        let radius = s.speakerRadiusMeters * s.sideDistanceFactor
        let angle = s.sideAzimuthDeg * .pi/180
        let scale = s.erPreset.roomScale
        let center = SIMD3(max(2.4*scale,radius+0.5),max(1.5,1.5*scale),max(3.2*scale,radius+0.5))
        // Adaptive buffers use L,R,C order. The centre shares the same
        // listener distance, elevation and room dimensions as the side pair.
        let sourceAngle = side == 2 ? 0 : (side >= 3 ? angle/2 : angle)
        let location = center + SIMD3((side==0 || side==3 ? -1:1)*radius*sin(sourceAngle),s.sideElevationMeters,-radius*cos(sourceAngle))
        return ImageSourceRoom.firstOrder(dimensions:center*2,source:location,listener:center,
            reflection:[0.64,0.64,0.32,0.45,0.56,0.52])
    }
    static func quadFormat(_ rate: Double) -> AVAudioFormat {
        let layout = AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_Quadraphonic)!
        return AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:rate,interleaved:false,channelLayout:layout)
    }
    /// Allpass histories cross publication boundaries. A published prefix is
    /// immutable even while the next buffers are still being calculated.
    final class Mapper {
        struct Diffuser {
            var history: [Float]
            var cursor = 0
            let gain: Float
            mutating func sample(_ x: Float) -> Float {
                let wet = history[cursor] - gain*x
                history[cursor] = x + gain*wet
                cursor += 1
                if cursor == history.count { cursor = 0 }
                return wet*0.70710678
            }
        }
        let input: AVAudioPCMBuffer
        let buffers: [AVAudioPCMBuffer]
        private var filters = [Diffuser]()
        private var diffusion: AdaptiveDiffusion?
        private let parametricAmbient: Bool
        private let parametricCoherence: Double
        init?(_ input: AVAudioPCMBuffer, config: SpatialPrepConfig, diskBacked: Bool = false) {
            parametricAmbient = config.parametricScene && config.ambient == .diffuse
            parametricCoherence = ParametricSpatial.targetCoherence(diffusionAmount: config.diffusionAmount)
            let route=config.ambient
            self.input = input
            let rate = input.format.sampleRate
            guard input.format.channelCount == 2, let mono = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1) else { return nil }
            func make(_ fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
                guard let b = PreparedPCMAllocator.make(fmt,frames:input.frameLength,diskBacked:diskBacked) else { return nil }
                b.frameLength = input.frameLength
                return b
            }
            switch route {
            case .bed: buffers = []
            case .points:
                guard let l = PCMWindow.view(input,channel:0), let r = PCMWindow.view(input,channel:1) else { return nil }
                buffers = [l,r]
            case .quad:
                guard let q = make(SpatialScene.quadFormat(rate)) else { return nil }
                buffers = [q]
            case .diffuse, .multiband:
                let out = (0..<4).compactMap { _ in make(mono) }
                guard out.count == 4 else { return nil }
                buffers = out
                if route == .multiband {
                    diffusion=config.makeDiffusion(rate:rate)
                    return
                }
                // Decorrelate the two angles, keeping each mirror pair identical.
                // Previously both left allpasses used the shorter delay.
                let delays: [Double] = config.parametricScene
                    ? [0.0029, 0.0029, 0.0073, 0.0073]
                    : [0.0037, 0.0037, 0.0078, 0.0078]
                let gains: [Float] = config.parametricScene
                    ? [0.62, 0.62, -0.61, -0.61]
                    : [0.53, 0.53, -0.47, -0.47]
                for ch in delays.indices {
                    let delay = delays[ch]
                    filters.append(Diffuser(history:[Float](repeating:0,count:max(1,Int((rate*delay).rounded()))),
                                            gain:gains[ch]))
                }
            }
        }
        func fill(_ span: Range<Int>, cancelled: () -> Bool) -> Bool {
            guard let x = input.floatChannelData else { return false }
            if buffers.count == 1 {
                guard let y = buffers[0].floatChannelData else { return false }
                for i in span {
                    if i%32768 == 0 && cancelled() { return false }
                    y[0][i] = 0.5*x[0][i]; y[1][i] = 0.5*x[1][i]
                    y[2][i] = 0.8660254*x[0][i]; y[3][i] = 0.8660254*x[1][i]
                }
            }
            if let diffusion {
                let out=buffers.compactMap { $0.floatChannelData?[0] }
                guard out.count==4 else { return false }
                for i in span {
                    if i%8192==0 && cancelled() { return false }
                    let y=diffusion.process(x[0][i],x[1][i])
                    out[0][i]=y[0]; out[1][i]=y[1]; out[2][i]=y[2]; out[3][i]=y[3]
                }
            }
            if parametricAmbient, !filters.isEmpty, buffers.count == 4 {
                let out = buffers.compactMap { $0.floatChannelData?[0] }
                guard out.count == 4 else { return false }
                var f0 = filters[0], f1 = filters[1], f2 = filters[2], f3 = filters[3]
                let gamma = parametricCoherence
                for i in span {
                    if i%16384 == 0 && cancelled() { return false }
                    let xl = Double(x[0][i]), xr = Double(x[1][i])
                    let d0 = Double(f0.sample(x[0][i])), d1 = Double(f1.sample(x[1][i]))
                    let d2 = Double(f2.sample(x[0][i])), d3 = Double(f3.sample(x[1][i]))
                    let y = ParametricSpatial.ambientBranches(left: xl, right: xr,
                        decorrelatedL: (d0 + d2)*0.5, decorrelatedR: (d1 + d3)*0.5, targetCoherence: gamma)
                    out[0][i] = Float(y[0]); out[1][i] = Float(y[1])
                    out[2][i] = Float(y[2]); out[3][i] = Float(y[3])
                }
                filters[0] = f0; filters[1] = f1; filters[2] = f2; filters[3] = f3
                return !cancelled()
            }
            for ch in filters.indices {
                guard let y = buffers[ch].floatChannelData?[0] else { return false }
                var filter = filters[ch]
                for i in span {
                    if i%32768 == 0 && cancelled() { return false }
                    y[i] = filter.sample(x[ch%2][i])
                }
                filters[ch] = filter
            }
            return !cancelled()
        }
    }
}
