import AVFoundation
import Foundation

/// 升频后的整曲离线空间预处理。滤波使用 Double 状态，输出只落一次 Float32。
public enum SpatialPreprocessor {
    public static func process(
        stereo: AVAudioPCMBuffer,
        config: SpatialPrepConfig,
        music: MusicGuidance = .init(),
        work: PreparationWork? = nil,
        onPrefix: ((SpatialChannels, Int) -> Void)? = nil,
        tailFrames: Int = 0,
        probe: ((String, Double, Range<Int>, [UnsafePointer<Float>]) -> Void)? = nil,
        evidence: SpatialAudit.Evidence? = nil,
        isCancelled: () -> Bool = { false }
    ) -> SpatialChannels? {
        let total = Int(stereo.frameLength)
        guard tailFrames >= 0, tailFrames < total else { return nil }
        let frames = total - tailFrames
        guard frames > 0, stereo.format.channelCount == 2, !stereo.format.isInterleaved,
              let source = stereo.floatChannelData else { return nil }
        let fs = stereo.format.sampleRate
        guard fs > 0 else { return nil }
        probe?("spatialInput", fs, 0..<frames, [UnsafePointer(source[0]), UnsafePointer(source[1])])
        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: fs,
            channels: 1,
            interleaved: false
        )!

        func makeMono() -> (AVAudioPCMBuffer, UnsafeMutablePointer<Float>)? {
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: monoFormat,
                frameCapacity: AVAudioFrameCount(total)
            ), let data = buffer.floatChannelData else { return nil }
            buffer.frameLength = AVAudioFrameCount(total)
            if tailFrames > 0 { data[0].advanced(by:frames).update(repeating:0,count:tailFrames) }
            return (buffer, data[0])
        }

        func room(_ buffer: AVAudioPCMBuffer, send: Double, variant: Int = 0) -> Bool {
            guard let data = buffer.floatChannelData else { return false }
            return SpatialRoomProcessor.process(
                input: data[0], output: data[0], count: total,
                sampleRate: fs, config: config, send: send, channelVariant: variant,
                isCancelled: isCancelled
            )
        }

        switch config.layout {
        case .adaptive:
            guard let (leftBuffer, primaryL) = makeMono(),
                  let (rightBuffer, primaryR) = makeMono(),
                  let ambient = AVAudioPCMBuffer(pcmFormat: stereo.format, frameCapacity: stereo.frameLength),
                  let destination = ambient.floatChannelData else { return nil }
            ambient.frameLength = stereo.frameLength
            if tailFrames > 0 {
                for c in 0..<2 { destination[c].advanced(by:frames).update(repeating:0,count:tailFrames) }
            }
            let amount = Float(min(max(config.adaptiveAmbientBlend, 0), 1))
            guard let mapper = SpatialScene.Mapper(ambient,config:config) else { return nil }
            let frontRoom = SpatialRoomProcessor.FrontRoom(rate:fs,config:config)
            let late = SpatialRoomProcessor.LateField(rate:fs,config:config)
            let tail = config.separateTail ? SpatialChannels.makeTail(stereo.format,stereo.frameLength,fdn:config.fdnEnabled) : nil
            guard !config.separateTail || tail != nil else { return nil }
            let monoCenter = config.centerAllocation > 0 ? makeMono() : nil
            guard monoCenter != nil || config.centerAllocation == 0 else { return nil }
            var front = [leftBuffer,rightBuffer] + (monoCenter.map { [$0.0] } ?? [])
            var panner = FrontPanner(rate:fs, parametricScene: config.parametricScene)
            if config.fiveDirections {
                for _ in 0..<3 {
                    guard let plane = makeMono() else { return nil }
                    front.append(plane.0)
                }
            }
            let result = SpatialChannels(layout:.adaptive, buffers:front,
                monoFormat:monoFormat, stereoBuffer:ambient, routed:mapper.buffers, lateBed:tail)
            if amount == 0 {
                // No decomposition at zero blend. Two direct point sources
                // plus a silent bed, without a redundant whole-track STFT.
                for i in 0..<frames {
                    if i % 16384 == 0 && isCancelled() { return nil }
                    primaryL[i] = source[0][i]; primaryR[i] = source[1][i]
                    destination[0][i] = 0; destination[1][i] = 0
                }
            } else {
                work?.stage("分解主声和环境声")
                let completed: Bool
                switch config.primaryAmbientAlgorithm {
                case .covarianceModel:
                    if config.modelVersion == SpatialModelVersion.posteriorWiener {
                        guard let processor = PosteriorPrimaryAmbientProcessor(sampleRate: fs,
                            transientProtection: config.primaryTransientProtection,
                            bassProtection: config.primaryBassProtection,
                            ambientLearning: config.primaryAmbientLearning,
                            imagePreservation: config.primaryImagePreservation,
                            statisticalShrinkage: config.primaryStatisticalShrinkage,
                            stabilizeCenter: config.stabilizeCenter,
                            stateSpacePrior: config.stateSpacePrior) else { return nil }
                        processor.auditEvidence = evidence
                        completed = processor.process(left: source[0], right: source[1],
                            primaryLeft: primaryL, primaryRight: primaryR,
                            ambientLeft: destination[0], ambientRight: destination[1],
                            frameCount: frames, isCancelled: isCancelled)
                    } else if config.modelVersion == SpatialModelVersion.priorAPES {
                        guard let processor = PriorGuidedAPESProcessor(sampleRate: fs,
                            transientProtection: config.primaryTransientProtection,
                            bassProtection: config.primaryBassProtection,
                            ambientLearning: config.primaryAmbientLearning, imagePreservation: config.primaryImagePreservation,
                            statisticalShrinkage: config.primaryStatisticalShrinkage,
                            stabilizeCenter: config.stabilizeCenter,
                            stateSpacePrior: config.stateSpacePrior) else { return nil }
                        completed = processor.process(left: source[0], right: source[1],
                            primaryLeft: primaryL, primaryRight: primaryR,
                            ambientLeft: destination[0], ambientRight: destination[1],
                            frameCount: frames, isCancelled: isCancelled)
                    } else if config.modelVersion == SpatialModelVersion.paramWiener {
                        guard let processor = ParametricWienerPAModel(sampleRate: fs,
                            transientProtection: config.primaryTransientProtection,
                            bassProtection: config.primaryBassProtection,
                            ambientLearning: config.primaryAmbientLearning,
                            statisticalShrinkage: config.primaryStatisticalShrinkage,
                            stabilizeCenter: config.stabilizeCenter,
                            stateSpacePrior: config.stateSpacePrior) else { return nil }
                        completed = processor.process(left: source[0], right: source[1],
                            primaryLeft: primaryL, primaryRight: primaryR,
                            ambientLeft: destination[0], ambientRight: destination[1],
                            frameCount: frames, parallel: true, isCancelled: isCancelled)
                    } else {
                        guard let processor = ModelPrimaryAmbientProcessor(sampleRate: fs,
                            transientProtection: config.primaryTransientProtection,
                            bassProtection: config.primaryBassProtection,
                            ambientLearning: config.primaryAmbientLearning,
                            imagePreservation: config.primaryImagePreservation,
                            focus:config.refine ? 0 : config.effectiveFocus, statisticalShrinkage:config.primaryStatisticalShrinkage, stabilizeCenter:config.stabilizeCenter, multiResolution:config.multiResolution,covarianceStrength:config.covarianceStrength, confidenceProtection:config.confidenceProtection,
                            stateSpacePrior: config.stateSpacePrior) else { return nil }
                        processor.auditEvidence = evidence
                        completed = processor.process(left: source[0], right: source[1],
                            primaryLeft: primaryL, primaryRight: primaryR,
                            ambientLeft: destination[0], ambientRight: destination[1],
                            frameCount: frames, isCancelled: isCancelled)
                    }
                case .classic:
                    guard let processor = PrimaryAmbientProcessor(sampleRate: fs, stabilizeCenter:config.stabilizeCenter) else { return nil }
                    completed = processor.process(left: source[0], right: source[1],
                        primaryLeft: primaryL, primaryRight: primaryR,
                        ambientLeft: destination[0], ambientRight: destination[1],
                        frameCount: frames, isCancelled: isCancelled)
                case .enhanced:
                    guard let processor = EnhancedPrimaryAmbientProcessor(sampleRate: fs,
                        transientProtection: config.primaryTransientProtection,
                        bassProtection: config.primaryBassProtection,
                        imbalanceConstraint: config.primaryImbalanceConstraint, stabilizeCenter:config.stabilizeCenter) else { return nil }
                    completed = processor.process(left: source[0], right: source[1],
                        primaryLeft: primaryL, primaryRight: primaryR,
                        ambientLeft: destination[0], ambientRight: destination[1],
                        frameCount: frames, isCancelled: isCancelled)
                }
                guard completed else { return nil }
                probe?("paPrimaryBeforeRefinement", fs, 0..<frames, [UnsafePointer(primaryL), UnsafePointer(primaryR)])
                probe?("paResidualBeforeRefinement", fs, 0..<frames, [UnsafePointer(destination[0]), UnsafePointer(destination[1])])
                var sender = ResidualRouting.Sender(config,amount)
                var guidance: MusicGuidance?
                var nonBlockingGuidance: MusicGuidance?
                var routedThrough = 0
                func commit(_ batch: Range<Int>) -> Bool {
                    // While the helper runs, use this CPU time for the next
                    // windows. Keep the residual in its final allocation.
                    if batch.upperBound < frames, config.understand, !config.nonBlockingMusicPrior, work?.hasTimeline == false {
                        work?.stage("并行精修与乐器分析 · " + String(batch.upperBound*100/frames) + "%")
                        return !isCancelled()
                    }
                    let span = routedThrough..<batch.upperBound
                    routedThrough = batch.upperBound
                    var routeMusic = guidance ?? music
                    var blend: ((Double) -> Double)? = nil
                    if config.understand && config.nonBlockingMusicPrior {
                        if let cached = nonBlockingGuidance {
                            routeMusic = cached
                        } else if work == nil || work?.hasTimeline == true {
                            let full = work?.waitForMusic(isCancelled) ?? music
                            nonBlockingGuidance = full
                            routeMusic = full
                        } else {
                            routeMusic = .init()
                        }
                        let hasCurve = !routeMusic.vocal.isEmpty || !routeMusic.drum.isEmpty || !routeMusic.bass.isEmpty
                        if hasCurve {
                            let t0 = work?.nonBlockingBlendStart(markAt: Double(span.lowerBound)/fs) ?? 0
                            blend = { t in MusicPriorBlender.weight(atMediaTime: t, blendStart: t0) }
                        } else {
                            blend = { _ in 0 }
                        }
                    } else if guidance == nil {
                        guidance = config.understand ? work?.waitForMusic(isCancelled) ?? music : music
                        routeMusic = guidance ?? music
                    }
                    if config.refine {
                        probe?("residualAfterCombinedRefinement", fs, span, [UnsafePointer(destination[0]), UnsafePointer(destination[1])])
                    }
                    guard !isCancelled(),
                          ResidualRouting.route(source,primaryL,primaryR,destination,amount:amount,
                            config:config,music:routeMusic,rate:fs,span:span,state:&sender,blendWeight:blend,cancelled:isCancelled)
                    else { return false }
                    probe?("frontBeforeRoom", fs, span, [UnsafePointer(primaryL), UnsafePointer(primaryR)])
                    probe?("ambientSendBeforeMapping", fs, span, [UnsafePointer(destination[0]), UnsafePointer(destination[1])])
                    guard frontRoom?.apply(primaryL,primaryR,span,cancelled:isCancelled) != false,
                          late?.fill(primaryL,primaryR,tail,span,cancelled:isCancelled) != false,
                          ResidualRouting.allocate(primaryL,primaryR,monoCenter?.1,span,config.centerAllocation,isCancelled),
                          panner.apply(front,span,cancelled:isCancelled),
                          mapper.fill(span,cancelled:isCancelled) else { return false }
                    if let probe {
                        let frontSamples = front.compactMap { $0.floatChannelData.map { UnsafePointer($0[0]) } }
                        for (i,bus) in mapper.buffers.enumerated() {
                            if let planes = bus.floatChannelData {
                                probe("ambientDirection"+String(i),fs,span,(0..<Int(bus.format.channelCount)).map { UnsafePointer(planes[$0]) })
                            }
                        }
                        probe("frontAfterRoomAndCenterAllocation", fs, span, frontSamples)
                        if let tail, let data = tail.floatChannelData {
                            let channels = (0..<Int(tail.format.channelCount)).map { UnsafePointer(data[$0]) }
                            probe("separateLateField", fs, span, channels)
                        }
                    }
                    if span.upperBound < frames {
                        work?.stage(config.refinement.label + " 精修 · " + String(span.upperBound*100/frames) + "%")
                        onPrefix?(result,span.upperBound)
                    }
                    return true
                }
                if config.refine {
                    work?.stage(config.refinement.label + " 精修")
                    guard ResidualRouting.refine(source,primaryL,primaryR,destination,
                            center:monoCenter?.1,frames:frames,rate:fs,stabilizeCenter:config.stabilizeCenter,mode:config.refinement,
                            protectSustains:config.protectSustains,
                            focus:config.effectiveFocus,transientProtection:config.primaryTransientProtection,probe:probe,commit:commit,continuity:config.refineContinuity,cancelled:isCancelled) else { return nil }
                } else if !commit(0..<frames) { return nil }
                // Flush the same causal state. Never expose padding to STFT, WPE,
                // the zero-phase split, or track-level statistics.
                if tailFrames > 0 {
                    let span = frames..<total
                    guard frontRoom?.apply(primaryL,primaryR,span,cancelled:isCancelled) != false,
                          late?.fill(primaryL,primaryR,tail,span,cancelled:isCancelled) != false,
                          ResidualRouting.allocate(primaryL,primaryR,monoCenter?.1,span,config.centerAllocation,isCancelled),
                          panner.apply(front,span,cancelled:isCancelled),
                          mapper.fill(span,cancelled:isCancelled) else { return nil }
                }
                return result
            }
            guard frontRoom?.apply(primaryL,primaryR,0..<total,cancelled:isCancelled) != false else { return nil }
            guard late?.fill(primaryL,primaryR,tail,0..<total,cancelled:isCancelled) != false else { return nil }
            return mapper.fill(0..<total,cancelled:isCancelled) ? result : nil
        case .crossfeed:
            guard let buffer = AVAudioPCMBuffer(pcmFormat: stereo.format,
                                                frameCapacity: stereo.frameLength),
                  let destination = buffer.floatChannelData else { return nil }
            buffer.frameLength = stereo.frameLength
            applyNaturalCrossfeed(left: source[0], right: source[1],
                outputLeft: destination[0], outputRight: destination[1],
                count: total, sampleRate: fs, config: config)
            return SpatialChannels(layout: .crossfeed, buffers: [], monoFormat: nil, stereoBuffer: buffer)
        case .ambienceBed:
            guard config.roomEnabled else {
                return SpatialChannels(layout: .ambienceBed, buffers: [], monoFormat: nil)
            }
            guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: stereo.format,
                    frameCapacity: AVAudioFrameCount(total)
                  ),
                  let destination = buffer.floatChannelData else { return nil }
            buffer.frameLength = AVAudioFrameCount(total)
            let bytes = total * MemoryLayout<Float>.stride
            memcpy(destination[0], source[0], bytes)
            memcpy(destination[1], source[1], bytes)
            // 分别处理右声道，形成轻微去相关的左右房间反射。
            guard room(buffer, send: config.sideReverbBlend, variant: 0),
                  SpatialRoomProcessor.process(
                    input: destination[1], output: destination[1], count: total,
                    sampleRate: fs, config: config, send: config.sideReverbBlend, channelVariant: 1,
                    isCancelled: isCancelled
                  ) else { return nil }
            return SpatialChannels(
                layout: .ambienceBed, buffers: [], monoFormat: nil, stereoBuffer: buffer
            )

        case .msThree:
            guard let (mBuf, m) = makeMono(),
                  let (sBuf, s) = makeMono(),
                  let (nBuf, n) = makeMono() else { return nil }
            let left = source[0]
            let right = source[1]
            let cg = Float(config.centerGain)
            for i in 0..<frames {
                m[i] = (left[i] + right[i]) * 0.5 * cg
                s[i] = (left[i] - right[i]) * 0.5
            }

            // 四个互补频段只增益一次。低通与残差之和等于输入，避免旧版
            // “高频侧增益 + 高频柔化”在同一频段重复衰减。
            var low = Array(UnsafeBufferPointer(start: s, count: frames))
            low.withUnsafeMutableBufferPointer {
                applyZeroPhaseLowPass($0.baseAddress!, count: frames, sampleRate: fs, cutoffHz: config.bassMonoHz)
            }
            var lowerMid = [Float](repeating: 0, count: frames)
            var upperMid = [Float](repeating: 0, count: frames)
            for i in 0..<frames { lowerMid[i] = s[i] - low[i] }
            lowerMid.withUnsafeMutableBufferPointer {
                applyZeroPhaseLowPass($0.baseAddress!, count: frames, sampleRate: fs, cutoffHz: config.sideMidCrossoverHz)
            }
            for i in 0..<frames { upperMid[i] = s[i] - low[i] - lowerMid[i] }
            upperMid.withUnsafeMutableBufferPointer {
                applyZeroPhaseLowPass($0.baseAddress!, count: frames, sampleRate: fs, cutoffHz: config.hfSoftenFcHz)
            }
            let lowGain = config.bassMonoEnabled ? 0 : Float(pow(10.0, config.sideLowGainDb / 20.0))
            let midGain = Float(pow(10.0, config.sideMidGainDb / 20.0))
            let upperGain = Float(pow(10.0, config.sideUpperMidGainDb / 20.0))
            let highGain = Float(pow(10.0, config.sideHighGainDb / 20.0))
            for i in 0..<frames {
                let high = s[i] - low[i] - lowerMid[i] - upperMid[i]
                s[i] = low[i] * lowGain + lowerMid[i] * midGain
                    + upperMid[i] * upperGain + high * highGain
            }
            let sg = Float(config.sideGain)
            for i in 0..<frames { s[i] *= sg }
            guard room(mBuf, send: config.centerReverbBlend),
                  room(sBuf, send: config.sideReverbBlend) else { return nil }
            for i in 0..<total { n[i] = -s[i] }
            return SpatialChannels(layout: .msThree, buffers: [mBuf, sBuf, nBuf], monoFormat: monoFormat)

        case .directStereo, .speakerNatural, .stereoMonitor:
            guard let (lBuf, lo) = makeMono(),
                  let (rBuf, ro) = makeMono() else { return nil }
            let left = source[0]
            let right = source[1]
            if config.layout != .speakerNatural {
                for i in 0..<frames {
                    lo[i] = left[i]
                    ro[i] = right[i]
                }
            } else {
                applyNaturalCrossfeed(
                    left: left, right: right, outputLeft: lo, outputRight: ro,
                    count: frames, sampleRate: fs, config: config
                )
            }
            if config.layout != .stereoMonitor {
                guard room(lBuf, send: config.sideReverbBlend, variant: 0),
                      room(rBuf, send: config.sideReverbBlend, variant: 1) else { return nil }
            }
            var tail: AVAudioPCMBuffer?
            if let late = SpatialRoomProcessor.LateField(rate:fs,config:config) {
                tail = SpatialChannels.makeTail(stereo.format,stereo.frameLength,fdn:config.fdnEnabled)
                guard late.fill(lo,ro,tail,0..<total,cancelled:isCancelled) else { return nil }
            }
            return SpatialChannels(layout: config.layout, buffers: [lBuf, rBuf], monoFormat: monoFormat,lateBed:tail)
        }
    }

    // MARK: - 自然音箱 Crossfeed

    private static func applyNaturalCrossfeed(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        outputLeft: UnsafeMutablePointer<Float>,
        outputRight: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        config: SpatialPrepConfig
    ) {
        var processor = CrossfeedProcessor(sampleRate: sampleRate,
            cutoffHz: config.naturalCutoffHz, delayMs: config.naturalDelayMs,
            gainDb: config.naturalCrossfeedDb, compensateCenter: config.layout == .crossfeed)
        for i in 0..<count {
            let result = processor.process(left: Double(left[i]), right: Double(right[i]))
            outputLeft[i] = Float(result.left)
            outputRight[i] = Float(result.right)
        }
    }

    // MARK: - 零相位滤波

    /// 正反向 RBJ low-pass，用于分频段处理而不增加群延迟。
    public static func applyZeroPhaseLowPass(
        _ data: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        cutoffHz: Double
    ) {
        guard count > 8, sampleRate > 0, cutoffHz > 0, cutoffHz < sampleRate / 2 else { return }
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosine = cos(w0), sine = sin(w0)
        let alpha = sine * 0.5 * sqrt(2.0)
        let b0 = (1 - cosine) / 2, b1 = 1 - cosine, b2 = (1 - cosine) / 2
        let a0 = 1 + alpha, a1 = -2 * cosine, a2 = 1 - alpha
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

    /// 正反向各滤一遍：幅度 = 每遍²，相位为零。`netGainDb` 是高频总增益。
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
        let alpha = sinW * 0.5 * sqrt(2.0)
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
