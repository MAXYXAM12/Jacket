import AVFAudio
import Foundation

public struct FullTrackAuditJob: Codable, Sendable {
    public var trackPaths: [String]
    public var trackLabels: [String]
    public var candidates: [SpatialStageCandidate]
    public var windowFractions: [Double]
    public var windowSeconds: Double
    public var offlineWindows: Bool
    public var sourcePreGainForPeakProtection: Bool

    public init(trackPaths: [String], trackLabels: [String], candidates: [SpatialStageCandidate], windowFractions: [Double] = [0.22, 0.58], windowSeconds: Double = 24.0, offlineWindows: Bool = true, sourcePreGainForPeakProtection: Bool = false) {
        self.trackPaths = trackPaths
        self.trackLabels = trackLabels
        self.candidates = candidates
        self.windowFractions = windowFractions
        self.windowSeconds = windowSeconds
        self.offlineWindows = offlineWindows
        self.sourcePreGainForPeakProtection = sourcePreGainForPeakProtection
    }
}

public struct FullTrackAuditRecord: Codable, Sendable {
    public var trackIndex: Int
    public var trackLabel: String
    public var trackDurationSec: Double
    public var candidateID: String
    public var candidateLabel: String
    public var windowIndex: Int
    public var startSeconds: Double
    public var windowSeconds: Double

    public var prepWallSeconds: Double
    public var prepRealTimeFactor: Double
    public var headroomGainDb: Double
    public var preGainDb: Double

    public var outputDomain: String
    public var specShapeErrDb: Double
    public var earSpecErrDb: Double
    public var ildSpecErrDb: Double
    public var combRippleDb: Double
    public var iaccOut: Double
    public var iaccDelta: Double
    public var sideMidDeltaVsRefDb: Double
    public var monoFoldDb: Double
    public var crestChangeDb: Double
    public var pumpingRatioDb: Double
    public var loudnessOffsetVsInputDb: Double
    public var truePeakDbTP: Double
    public var nonfiniteSamples: Int
    public var safetyPassed: Bool
    public var musicGuidanceVocalCount: Int? = nil
    public var musicGuidanceDrumCount: Int? = nil
    public var musicGuidanceBassCount: Int? = nil
    public var musicGuidanceStatus: String? = nil
}

public enum SpatialFullTrackAudit {
    @MainActor
    private static func renderPreparedWindow(prepared: PreparedAudio, settings sIn: SpatialSettings, startSec: Double, durationSec: Double, headroomGain: Float) async throws -> (l: [Double], r: [Double], domain: String, nonfinite: Int) {
        let rate = prepared.buffer.format.sampleRate
        let chOpt = prepared.spatial
        let totalAvail = Int(prepared.buffer.frameLength)
        let start = max(0, min(totalAvail - 1, Int((startSec * rate).rounded())))
        var end = min(totalAvail, Int(((startSec + durationSec) * rate).rounded()))
        if let ch = chOpt {
            for b in ch.buffers { end = min(end, Int(b.frameLength)) }
            for b in ch.routed { end = min(end, Int(b.frameLength)) }
            if let lt = ch.lateBed { end = min(end, Int(lt.frameLength)) }
            if let sb = ch.stereoBuffer { end = min(end, Int(sb.frameLength)) }
        }
        guard end - start > Int(rate) else { throw NSError(domain: "FullTrackAudit", code: 1) }
        let winFrames = end - start

        var s = sIn
        s.trackingEnabled = false
        s.manualYawEnabled = false
        if s.usesPhase || s.next.backend == .phase { s.next.backend = .hrtfHQ }
        s.normalize()

        if s.layout == .crossfeed || s.enabled == false {
            let src = s.layout == .crossfeed ? (chOpt?.stereoBuffer ?? prepared.buffer) : prepared.buffer
            guard let d = src.floatChannelData else { throw NSError(domain: "FullTrackAudit", code: 2) }
            var l = [Double](repeating: 0, count: winFrames), r = [Double](repeating: 0, count: winFrames)
            for i in 0..<winFrames { l[i] = Double(d[0][start + i]) * Double(headroomGain); r[i] = Double(d[1][start + i]) * Double(headroomGain) }
            return (l, r, "speakerFeed", 0)
        }

        guard let ch = chOpt else { throw NSError(domain: "FullTrackAudit", code: 3) }
        var frontSliced: [AVAudioPCMBuffer] = []
        for b in ch.buffers {
            guard let v = PCMWindow.view(b, start: start, end: end) else { throw NSError(domain: "FullTrackAudit", code: 4) }
            frontSliced.append(v)
        }
        var routedSliced: [AVAudioPCMBuffer] = []
        for b in ch.routed {
            guard let v = PCMWindow.view(b, start: start, end: end) else { throw NSError(domain: "FullTrackAudit", code: 5) }
            routedSliced.append(v)
        }
        let sbSliced = ch.stereoBuffer.flatMap { PCMWindow.view($0, start: start, end: end) }
        let tailSliced = ch.lateBed.flatMap { PCMWindow.view($0, start: start, end: end) }
        let slicedCh = SpatialChannels(layout: ch.layout, buffers: frontSliced, monoFormat: ch.monoFormat, stereoBuffer: sbSliced, routed: routedSliced, lateBed: tailSliced)
        guard let stereoInView = PCMWindow.view(prepared.buffer, start: start, end: end) else { throw NSError(domain: "FullTrackAudit", code: 6) }

        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        var engine: AVAudioEngine? = AVAudioEngine()
        var renderer: SpatialRenderer? = SpatialRenderer(engine: engine!)
        defer {
            renderer?.stop(); engine?.stop(); renderer?.disconnect(); engine?.reset()
            renderer = nil; engine = nil
        }
        guard let eng = engine, let rend = renderer else { throw NSError(domain: "FullTrackAudit", code: 7) }
        try eng.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        rend.apply(s)
        try rend.connect(layout: s.layout, outputFormat: format)
        rend.setHeadroomGain(max(0, min(1, headroomGain)))
        rend.setAdaptiveAudition(.combined)
        eng.prepare()
        try eng.start()
        try rend.schedule(channels: slicedCh, stereoBuffer: stereoInView, layout: s.layout, offset: 0, completion: {})
        rend.setManualListener(yawDegrees: 0)
        rend.play()

        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else { throw NSError(domain: "FullTrackAudit", code: 8) }
        var l = [Double](repeating: 0, count: winFrames), r = [Double](repeating: 0, count: winFrames)
        var offset = 0, nonfinite = 0
        while offset < winFrames {
            let want = AVAudioFrameCount(min(2048, winFrames - offset))
            var ok = false
            for _ in 0..<8 {
                let status = try eng.renderOffline(want, to: out)
                if status == .success { ok = true; break }
                if status == .cannotDoInCurrentContext { try? await Task.sleep(nanoseconds: 500_000); continue }
                throw NSError(domain: "FullTrackAudit", code: 9)
            }
            guard ok, let d = out.floatChannelData else { throw NSError(domain: "FullTrackAudit", code: 10) }
            for i in 0..<Int(want) {
                let lv = Double(d[0][i]), rv = Double(d[1][i])
                if !lv.isFinite { nonfinite += 1 }
                if !rv.isFinite { nonfinite += 1 }
                l[offset + i] = lv.isFinite ? lv : 0
                r[offset + i] = rv.isFinite ? rv : 0
            }
            offset += Int(want)
        }
        return (l, r, "binauralHRTF", nonfinite)
    }

    @MainActor
    public static func run(job: FullTrackAuditJob, progress: ((Int, Int, String) -> Void)? = nil) async throws -> [FullTrackAuditRecord] {
        let engine = SpatialCorpusRenderEngine(rate: 48_000)
        _ = try engine.prepareReferenceBank()
        let totalSteps = job.trackPaths.count * job.candidates.count * max(1, job.windowFractions.count)
        var done = 0
        var outRecords: [FullTrackAuditRecord] = []
        for (tIdx, path) in job.trackPaths.enumerated() {
            let url = URL(fileURLWithPath: path)
            let label = tIdx < job.trackLabels.count ? job.trackLabels[tIdx] : "track-\(tIdx)"
            let probe = try AVAudioFile(forReading: url)
            let durationSec = Double(probe.length) / probe.processingFormat.sampleRate
            for cand in job.candidates {
                var s = cand.settings
                s.trackingEnabled = false
                s.manualYawEnabled = false
                if s.usesPhase || s.next.backend == .phase { s.next.backend = .hrtfHQ }
                s.normalize()
                let cfg = SpatialPrepConfig(settings: s)
                let wantsMusic = cfg.understand && AppleCapabilities.music
                let work = PreparationWork(expectsMusic: wantsMusic, stage: { _ in })
                var guidanceTimeline: MusicGuidance? = nil
                if wantsMusic {
                    let music = await AppleWorker.guidance(url, persistToDisk: true)
                    work.supply(music)
                    guidanceTimeline = music
                }
                work.offlineWindows = job.offlineWindows
                let t0 = ProcessInfo.processInfo.systemUptime
                let prepared = try AudioPipeline.prepare(
                    url: url,
                    targetSampleRate: 48_000,
                    peakProtection: cand.peakProtection,
                    ceilingDb: cand.ceilingDb,
                    normalizationEnabled: false,
                    spatial: cfg,
                    converter: cand.preset?.converter,
                    work: work
                )
                let wall = ProcessInfo.processInfo.systemUptime - t0
                let fullDur = max(1.0, prepared.duration)
                let headroomGain = cand.peakProtection ? prepared.spatialHeadroomGain : 1.0
                let hrDb = 20 * log10(max(1e-12, Double(headroomGain)))
                let preGainDb = prepared.analysis.gainAppliedDb

                for (wIdx, frac) in job.windowFractions.enumerated() {
                    let maxStart = max(0.0, fullDur - job.windowSeconds - 0.5)
                    let startSec = max(0.0, min(maxStart, frac * maxStart))
                    let res = try await renderPreparedWindow(prepared: prepared, settings: s, startSec: startSec, durationSec: job.windowSeconds, headroomGain: headroomGain)
                    let rate = prepared.buffer.format.sampleRate
                    let n = res.l.count
                    let trimLo = Int(1.0 * rate), trimHi = max(trimLo + 1024, n - Int(0.5 * rate))
                    let lo = min(trimLo, max(0, n - 1024)), hi = max(lo + 1, trimHi)

                    // Clean stereo HRTF reference rendered directly from unspatialized prepared stereo buffer at ±30°.
                    let refSettings = cleanDirect30()
                    var lIn = [Double](repeating: 0, count: n), rIn = [Double](repeating: 0, count: n)
                    if let bd = prepared.buffer.floatChannelData {
                        let startIdx = max(0, min(Int(prepared.buffer.frameLength) - n, Int((startSec * rate).rounded())))
                        for i in 0..<n { lIn[i] = Double(bd[0][startIdx + i]); rIn[i] = Double(bd[1][startIdx + i]) }
                    }
                    let ref = try await renderCleanPair(lIn: lIn, rIn: rIn, rate: rate, settings: refSettings)

                    var rec = FullTrackAuditRecord(
                        trackIndex: tIdx, trackLabel: label, trackDurationSec: durationSec,
                        candidateID: cand.id, candidateLabel: cand.label,
                        windowIndex: wIdx, startSeconds: startSec, windowSeconds: Double(n) / rate,
                        prepWallSeconds: wall, prepRealTimeFactor: wall / fullDur,
                        headroomGainDb: hrDb, preGainDb: preGainDb,
                        outputDomain: res.domain,
                        specShapeErrDb: 0, earSpecErrDb: 0, ildSpecErrDb: 0, combRippleDb: 0,
                        iaccOut: 0, iaccDelta: 0, sideMidDeltaVsRefDb: 0, monoFoldDb: 0,
                        crestChangeDb: 0, pumpingRatioDb: 0, loudnessOffsetVsInputDb: 0,
                        truePeakDbTP: 0, nonfiniteSamples: res.nonfinite, safetyPassed: false
                    )
                    let cL = SpatialCorpusDSP.slice(res.l, from: lo, to: hi), cR = SpatialCorpusDSP.slice(res.r, from: lo, to: hi)
                    let rL = SpatialCorpusDSP.slice(ref.l, from: lo, to: hi), rR = SpatialCorpusDSP.slice(ref.r, from: lo, to: hi)
                    let inL = SpatialCorpusDSP.slice(lIn, from: lo, to: hi), inR = SpatialCorpusDSP.slice(rIn, from: lo, to: hi)
                    let cLUFS = LoudnessMeter.integratedLufs(channels: [cL, cR], sampleRate: rate)
                    let rLUFS = LoudnessMeter.integratedLufs(channels: [rL, rR], sampleRate: rate)
                    let inLUFS = LoudnessMeter.integratedLufs(channels: [inL, inR], sampleRate: rate)
                    let g = cLUFS.isFinite && rLUFS.isFinite ? pow(10.0, (rLUFS - cLUFS) / 20.0) : 1.0
                    let mL = cL.map { $0 * g }, mR = cR.map { $0 * g }
                    let sm = SpatialCorpusDSP.spectrumMetrics(estL: mL, estR: mR, refL: rL, refR: rR, rate: rate)
                    let eild = SpatialCorpusDSP.earAndIldMetrics(estL: mL, estR: mR, refL: rL, refR: rR, rate: rate)
                    rec.specShapeErrDb = sm.shapeErrDb
                    rec.combRippleDb = sm.combRippleDb
                    rec.earSpecErrDb = eild.earErr
                    rec.ildSpecErrDb = eild.ildErr
                    rec.iaccOut = SpatialCorpusDSP.finite(SpatialSignalDSP.iacc(mL, mR, maxLagSeconds: 0.001, sampleRate: rate))
                    rec.iaccDelta = SpatialCorpusDSP.finite(rec.iaccOut - SpatialSignalDSP.iacc(rL, rR, maxLagSeconds: 0.001, sampleRate: rate))
                    rec.sideMidDeltaVsRefDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.sideMidDb(l: mL, r: mR) - SpatialCorpusDSP.sideMidDb(l: rL, r: rR))
                    rec.monoFoldDb = SpatialCorpusDSP.monoFoldDb(l: cL, r: cR)
                    rec.crestChangeDb = SpatialCorpusDSP.finite(SpatialCorpusDSP.crestDb(l: cL, r: cR) - SpatialCorpusDSP.crestDb(l: rL, r: rR))
                    rec.pumpingRatioDb = SpatialCorpusDSP.pumpingRatioDb(candL: mL, candR: mR, refL: rL, refR: rR, rate: rate)
                    rec.loudnessOffsetVsInputDb = SpatialCorpusDSP.finite((cLUFS.isFinite ? cLUFS : 0) - (inLUFS.isFinite ? inLUFS : 0), 0)
                    var tpL = TruePeakMeter(), tpR = TruePeakMeter()
                    tpL.append(res.l); tpR.append(res.r)
                    rec.truePeakDbTP = SpatialCorpusDSP.finite(20 * log10(max(tpL.finishedPeak(), tpR.finishedPeak(), 1e-12)), -120)
                    rec.safetyPassed = res.nonfinite == 0 && rec.monoFoldDb > -18.0 && cLUFS.isFinite
                    if let gt = guidanceTimeline {
                        rec.musicGuidanceVocalCount = gt.vocal.count
                        rec.musicGuidanceDrumCount = gt.drum.count
                        rec.musicGuidanceBassCount = gt.bass.count
                        rec.musicGuidanceStatus = gt.status
                    }
                    outRecords.append(rec)
                    done += 1
                    if done % 2 == 0 || done == totalSteps { progress?(done, totalSteps, "\(label) · \(cand.id) w\(wIdx)") }
                }
            }
        }
        return outRecords
    }

    @MainActor
    private static func cleanDirect30() -> SpatialSettings {
        var s = SpatialCalibration.cleanSettings(layout: .directStereo, backend: .hrtfHQ)
        s.next.backend = .hrtfHQ; s.sideAzimuthDeg = 30; s.sideGain = 1; s.centerGain = 1
        s.sideLowGainDb = 0; s.sideMidGainDb = 0; s.sideHighGainDb = 0; s.sideUpperMidGainDb = 0
        s.sideReverbBlend = 0; s.centerReverbBlend = 0; s.erEnabled = false
        s.roomEnabledAcrossLayouts = false; s.next.lateEnabled = false; s.next.adaptiveRoom = false
        s.outputLimiter = false; s.distanceRolloffFactor = 0; s.speakerRadiusMeters = 1.5; s.distanceReferenceMeters = 1.5
        s.trackingEnabled = false; s.manualYawEnabled = true; s.manualYawDeg = 0
        s.normalize()
        return s
    }

    @MainActor
    private static func renderCleanPair(lIn: [Double], rIn: [Double], rate: Double, settings: SpatialSettings) async throws -> (l: [Double], r: [Double]) {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let frames = lIn.count
        func monoB(_ arr: [Double]) -> AVAudioPCMBuffer? {
            guard let b = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
            b.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { b.floatChannelData![0][i] = Float(arr[i]) }
            return b
        }
        guard let b0 = monoB(lIn), let b1 = monoB(rIn), let bed = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else {
            throw NSError(domain: "FullTrackAudit", code: 11)
        }
        bed.frameLength = AVAudioFrameCount(frames)
        let ch = SpatialChannels(layout: .directStereo, buffers: [b0, b1], monoFormat: monoFmt, stereoBuffer: bed)
        let out = try await SpatialCorpusRenderEngine.renderGraphOffline(channels: ch, stereo: bed, layout: .directStereo, settings: settings, frames: frames, headroomGain: 1, yawDeg: 0)
        return (out.l, out.r)
    }
}
