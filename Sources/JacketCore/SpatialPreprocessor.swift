import AVFoundation
import Foundation

/// 离线空间预处理：在升频后的 stereo Float32 缓冲上（整曲一次）完成
/// M/S 拆分、零相位高频侧搁架、三路增益，得到 mono Float32 缓冲。
///
/// 质量要点：滤波器状态用 Double 累积，只做一次 Float32 落盘（与 Jacket 的
/// 单一 Float32 转换一致）；整段处理不依赖任何峰值保护，不做限幅。
public enum SpatialPreprocessor {

    public static func process(
        stereo: AVAudioPCMBuffer,
        config: SpatialPrepConfig
    ) -> SpatialChannels? {
        let frames = Int(stereo.frameLength)
        guard frames > 0, let source = stereo.floatChannelData else { return nil }
        let fs = stereo.format.sampleRate
        guard fs > 0 else { return nil }
        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: fs,
            channels: 1,
            interleaved: false
        )!

        func makeMono() -> (AVAudioPCMBuffer, UnsafeMutablePointer<Float>)? {
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: monoFormat,
                frameCapacity: AVAudioFrameCount(frames)
            ), let data = buffer.floatChannelData else { return nil }
            buffer.frameLength = AVAudioFrameCount(frames)
            return (buffer, data[0])
        }

        switch config.layout {
        case .ambienceBed:
            return SpatialChannels(layout: .ambienceBed, buffers: [], monoFormat: nil)

        case .msThree:
            guard let (mBuf, m) = makeMono(),
                  let (sBuf, s) = makeMono(),
                  let (nBuf, n) = makeMono() else { return nil }
            let left = source[0]
            let right = source[1]
            let cg = Float(config.centerGain)
            // M, S 原始（S 先不乘增益，方便高频搁架按线性处理）
            for i in 0..<frames {
                let l = left[i], r = right[i]
                m[i] = (l + r) * 0.5 * cg
                s[i] = (l - r) * 0.5
            }
            if config.hfSoftenEnabled, config.hfSoftenDb < -0.001 {
                applyZeroPhaseHighShelf(
                    s,
                    count: frames,
                    sampleRate: fs,
                    cutoffHz: config.hfSoftenFcHz,
                    netGainDb: config.hfSoftenDb
                )
            }
            let sg = Float(config.sideGain)
            if abs(sg - 1) > 1e-6 {
                for i in 0..<frames {
                    let v = s[i] * sg
                    s[i] = v
                    n[i] = -v
                }
            } else {
                for i in 0..<frames { n[i] = -s[i] }
            }
            return SpatialChannels(layout: .msThree, buffers: [mBuf, sBuf, nBuf], monoFormat: monoFormat)

        case .directStereo:
            guard let (lBuf, lo) = makeMono(),
                  let (rBuf, ro) = makeMono() else { return nil }
            let left = source[0]
            let right = source[1]
            for i in 0..<frames {
                lo[i] = left[i]
                ro[i] = right[i]
            }
            return SpatialChannels(layout: .directStereo, buffers: [lBuf, rBuf], monoFormat: monoFormat)
        }
    }

    // MARK: - 零相位高频搁架（RBJ high-shelf，正向 + 反向各滤一遍）

    /// 正反向各滤一遍：幅度 = 每遍²，相位为零。`netGainDb` 是高频总增益
    /// （例如 −5 dB → 每遍 −2.5 dB）。滤波器状态用 Double，样本存储 Float32。
    public static func applyZeroPhaseHighShelf(
        _ data: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        cutoffHz: Double,
        netGainDb: Double
    ) {
        guard count > 8, sampleRate > 0, cutoffHz > 0, cutoffHz < sampleRate / 2 else { return }
        let perPassDb = netGainDb / 2
        let a = pow(10.0, perPassDb / 40.0)
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosW = cos(w0), sinW = sin(w0)
        let alpha = sinW * 0.5 * sqrt(2.0)          // shelf slope S = 1
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

        let b0 = a * ((a + 1) + (a - 1) * cosW + twoSqrtAAlpha)
        let b1 = -2 * a * ((a - 1) + (a + 1) * cosW)
        let b2 = a * ((a + 1) + (a - 1) * cosW - twoSqrtAAlpha)
        let a0 = (a + 1) - (a - 1) * cosW + twoSqrtAAlpha
        let a1 = 2 * ((a - 1) - (a + 1) * cosW)
        let a2 = (a + 1) - (a - 1) * cosW - twoSqrtAAlpha

        let nb0 = b0 / a0, nb1 = b1 / a0, nb2 = b2 / a0
        let na1 = a1 / a0, na2 = a2 / a0

        var z1 = 0.0, z2 = 0.0
        for i in 0..<count {
            let x = Double(data[i])
            let y = nb0 * x + z1
            z1 = nb1 * x - na1 * y + z2
            z2 = nb2 * x - na2 * y
            data[i] = Float(y)
        }
        z1 = 0.0; z2 = 0.0
        var i = count - 1
        while i >= 0 {
            let x = Double(data[i])
            let y = nb0 * x + z1
            z1 = nb1 * x - na1 * y + z2
            z2 = nb2 * x - na2 * y
            data[i] = Float(y)
            i -= 1
        }
    }
}
