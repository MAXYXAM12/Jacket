import AVFAudio
import CoreAudio
import Foundation
import JacketCore

private func peGetProp<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: inout T) -> Bool {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) == noErr }
}

private func peStrProp(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var strRef: CFString = "" as CFString
    var size = UInt32(MemoryLayout<CFString>.size)
    let st = withUnsafeMutablePointer(to: &strRef) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
    return st == noErr ? (strRef as String) : ""
}

private func peDefaultOut() -> (id: AudioObjectID, rate: Double, name: String) {
    var defID: AudioObjectID = 0
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var sz = UInt32(MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &defID)
    var rate: Float64 = 0
    _ = peGetProp(defID, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &rate)
    return (defID, rate, peStrProp(defID, kAudioObjectPropertyName))
}

private func peTapListCount() -> Int {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTapList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    let st = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    return st == noErr ? Int(size) / MemoryLayout<AudioObjectID>.size : -1
}

private func peFindProcessObject() -> AudioObjectID? {
    let pid = getpid()
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    let sys = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
    for id in ids {
        var p: pid_t = 0
        if peGetProp(id, kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal, &p), p == pid { return id }
    }
    return nil
}

private final class PhaseE2ETap {
    var lBuf: [Float] = []
    var rBuf: [Float] = []
    var writeCount = 0
    var capacityFrames = 0
    let lock = NSLock()
    var sr: Double = 48_000
    var tapID: AudioObjectID = 0, aggID: AudioObjectID = 0
    var ioProcID: AudioDeviceIOProcID?
    let off = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers)!

    func start() throws {
        let helper = AVAudioEngine()
        let stereoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Stereo)!)
        let hp = AVAudioPlayerNode()
        helper.attach(hp)
        helper.connect(hp, to: helper.mainMixerNode, format: stereoFmt)
        try helper.start()
        hp.play()
        var pObj: AudioObjectID?
        for _ in 0..<80 {
            if let p = peFindProcessObject() { pObj = p; break }
            usleep(25_000)
        }
        guard let procObj = pObj else { hp.stop(); helper.stop(); throw CheckError(message: "process object not registered in HAL") }
        let desc = CATapDescription()
        desc.processes = [procObj]
        desc.isMono = false
        desc.isMixdown = true
        desc.isExclusive = false
        desc.isPrivate = true
        desc.muteBehavior = .muted
        guard AudioHardwareCreateProcessTap(desc, &tapID) == noErr else { hp.stop(); helper.stop(); throw CheckError(message: "AudioHardwareCreateProcessTap failed") }
        let tapUID = peStrProp(tapID, kAudioTapPropertyUID)
        let aggDesc: [String: Any] = [
            "name": "JacketPhaseE2ETap",
            "uid": "com.jacket.phase.e2e.tap." + UUID().uuidString,
            "private": 1,
            "taps": [["uid": tapUID]]
        ]
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID) == noErr else { hp.stop(); helper.stop(); cleanup(); throw CheckError(message: "aggregate device create failed") }

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(aggID, &fmtAddr, 0, nil, &asbdSize, &asbd)
        sr = asbd.mSampleRate
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        capacityFrames = Int(sr * 90)
        lBuf = [Float](repeating: 0, count: capacityFrames)
        rBuf = [Float](repeating: 0, count: capacityFrames)
        let cap = capacityFrames

        let block: AudioDeviceIOBlock = { [self] (_, inInputData, _, _, _) in
            let nBuf = Int(inInputData.pointee.mNumberBuffers)
            guard nBuf > 0 else { return }
            let baseBuf = UnsafeRawPointer(inInputData).advanced(by: off).assumingMemoryBound(to: AudioBuffer.self)
            let b0 = baseBuf[0]
            guard let d0 = b0.mData else { return }
            let chInBuf = Int(b0.mNumberChannels)
            let frames = Int(b0.mDataByteSize) / (MemoryLayout<Float>.size * max(1, chInBuf))
            lock.lock()
            let nWrite = min(frames, cap - writeCount)
            if nWrite > 0 {
                let p0 = d0.assumingMemoryBound(to: Float.self)
                if chInBuf >= 2 || !nonInterleaved {
                    for f in 0..<nWrite { lBuf[writeCount + f] = p0[f * chInBuf]; rBuf[writeCount + f] = chInBuf >= 2 ? p0[f * chInBuf + 1] : p0[f * chInBuf] }
                } else {
                    for f in 0..<nWrite { lBuf[writeCount + f] = p0[f] }
                    if nBuf >= 2, let d1 = baseBuf[1].mData {
                        let p1 = d1.assumingMemoryBound(to: Float.self)
                        for f in 0..<nWrite { rBuf[writeCount + f] = p1[f] }
                    }
                }
                writeCount += nWrite
            }
            lock.unlock()
        }
        guard AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggID, nil, block) == noErr, let io = ioProcID else {
            hp.stop(); helper.stop(); cleanup(); throw CheckError(message: "IOProc create failed")
        }
        guard AudioDeviceStart(aggID, io) == noErr else {
            hp.stop(); helper.stop(); cleanup(); throw CheckError(message: "tap device start failed")
        }
        hp.stop()
        helper.stop()
    }

    func mark() -> Int {
        lock.lock(); defer { lock.unlock() }
        return writeCount
    }

    func rmsDb(from a: Int, to b: Int) -> Double {
        lock.lock(); defer { lock.unlock() }
        let lo = max(0, a), hi = min(writeCount, b)
        guard hi > lo else { return -120 }
        var e = 0.0
        for i in lo..<hi { e += Double(lBuf[i]) * Double(lBuf[i]) + Double(rBuf[i]) * Double(rBuf[i]) }
        return 10 * log10(e / Double(2 * (hi - lo)) + 1e-20)
    }

    func powers(from a: Int, to b: Int, freqs: [Double]) -> [Double: Double] {
        lock.lock()
        let lo = max(0, a), hi = min(writeCount, b)
        var l: [Double] = []
        if hi > lo { l = (lo..<hi).map { Double(lBuf[$0]) } }
        lock.unlock()
        var out: [Double: Double] = [:]
        let n = l.count
        guard n > 0 else { for f in freqs { out[f] = 0 }; return out }
        for f in freqs {
            let w = 2 * Double.pi * f / sr
            var re = 0.0, im = 0.0
            for i in 0..<n { re += l[i] * cos(w * Double(i)); im -= l[i] * sin(w * Double(i)) }
            out[f] = (re * re + im * im) / Double(n * n)
        }
        return out
    }

    func cleanup() {
        if let io = ioProcID, aggID != 0 {
            AudioDeviceStop(aggID, io)
            AudioDeviceDestroyIOProcID(aggID, io)
            ioProcID = nil
        }
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID); aggID = 0 }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID = 0 }
    }
}

private final class PhaseCounter { var n = 0 }

@MainActor
func runPhaseE2E() async throws {
    func peExpect(_ cond: Bool, _ msg: String) throws {
        if !cond { throw CheckError(message: "PHASE E2E: " + msg) }
    }
    func nap(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }

    let outBefore = peDefaultOut()
    let tapsBefore = peTapListCount()
    print("E2E default out before:", outBefore.name, "id=\(outBefore.id)", "rate=\(outBefore.rate)", "taps=\(tapsBefore)")

    let tap = PhaseE2ETap()
    try tap.start()
    defer { tap.cleanup() }
    let sr = tap.sr
    print("E2E tap running at rate", sr)

    let rate = 48_000.0
    let totalFrames = Int(rate * 8.0)
    func toneSegment(_ t: Double) -> Double {
        if t < 2.0 { return sin(2 * Double.pi * 440 * t) }
        if t < 4.0 { return sin(2 * Double.pi * 1200 * t) }
        return sin(2 * Double.pi * 700 * t)
    }
    let monoFmt = try require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false), "monoFmt")
    let stereoFmt = try require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false), "stereoFmt")
    let quadFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Quadraphonic)!)

    func makeMono(_ frames: Int, _ body: (Int) -> Double) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(frames))!
        b.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { b.floatChannelData![0][i] = Float(body(i)) }
        return b
    }
    let frontL = makeMono(totalFrames) { 0.30 * toneSegment(Double($0) / rate) }
    let frontR = makeMono(totalFrames) { 0.24 * toneSegment(Double($0) / rate) }
    let frontC = makeMono(totalFrames) { 0.12 * (toneSegment(Double($0) / rate) + 0.5) }
    let ambStereo = AVAudioPCMBuffer(pcmFormat: stereoFmt, frameCapacity: AVAudioFrameCount(totalFrames))!
    ambStereo.frameLength = AVAudioFrameCount(totalFrames)
    for i in 0..<totalFrames {
        let a = Float(0.08 * sin(2 * Double.pi * 180 * Double(i) / rate))
        ambStereo.floatChannelData![0][i] = a
        ambStereo.floatChannelData![1][i] = a * 0.8
    }
    let quad = AVAudioPCMBuffer(pcmFormat: quadFmt, frameCapacity: AVAudioFrameCount(totalFrames))!
    quad.frameLength = AVAudioFrameCount(totalFrames)
    for i in 0..<totalFrames {
        let l = ambStereo.floatChannelData![0][i], r = ambStereo.floatChannelData![1][i]
        quad.floatChannelData![0][i] = 0.5 * l
        quad.floatChannelData![1][i] = 0.5 * r
        quad.floatChannelData![2][i] = 0.43 * l
        quad.floatChannelData![3][i] = 0.43 * r
    }

    let avEngine = AVAudioEngine()
    let renderer = SpatialRenderer(engine: avEngine)

    // 1. Adaptive + PHASE + linear room send + limiter preference on
    var s = SpatialSettings.adaptiveReference
    s.enabled = true
    s.layout = .adaptive
    s.next.backend = .phase
    s.adaptiveAmbientBlend = 0.5
    s.next.ambient = .quad
    s.roomEnabledAcrossLayouts = true
    s.next.room = .apple
    s.erPreset = .smallRoom
    s.sideReverbBlend = 0.35
    s.next.lateEnabled = true
    s.outputLimiter = true
    s.trackingEnabled = false
    s.manualYawEnabled = false
    s.normalize()
    renderer.apply(s)
    try renderer.connect(layout: .adaptive, outputFormat: stereoFmt)

    let chAdaptive = SpatialChannels(layout: .adaptive, buffers: [frontL, frontR], monoFormat: monoFmt, stereoBuffer: ambStereo, routed: [quad])
    let boxA = PhaseCounter()
    try renderer.schedule(channels: chAdaptive, stereoBuffer: ambStereo, layout: .adaptive, offset: 0, completion: { boxA.n += 1 })
    try peExpect(renderer.phaseActive, "phaseActive must be true after adaptive schedule")
    let m0 = tap.mark()
    renderer.play()
    try await nap(650)
    let m1 = tap.mark()
    let e1 = renderer.currentElapsedSeconds() ?? -1
    let rms1 = tap.rmsDb(from: m0 + Int(0.15 * sr), to: m1)
    print(String(format: "E2E play 0.65s: elapsed=%.3f rms=%.2f dB isPlaying=%@ completion=%d", e1, rms1, String(renderer.isPlaying), boxA.n))
    try peExpect(e1 > 0.4 && e1 < 0.9, "elapsed after 0.65s play out of range: \(e1)")
    try peExpect(rms1 > -30, "PHASE adaptive output too quiet: \(rms1) dB")
    try peExpect(boxA.n == 0, "completion must not fire mid-track")

    renderer.pause()
    let p0 = tap.mark()
    let ep0 = renderer.currentElapsedSeconds() ?? -1
    try await nap(450)
    let ep1 = renderer.currentElapsedSeconds() ?? -1
    let p1 = tap.mark()
    let pauseRms = tap.rmsDb(from: p0 + Int(0.25 * sr), to: p1)
    print(String(format: "E2E pause 0.45s: elapsed drift=%.4fs (%.3f -> %.3f) pauseRms=%.2f dB (after 0.25s tail decay) isPlaying=%@", ep1 - ep0, ep0, ep1, pauseRms, String(renderer.isPlaying)))
    try peExpect(abs(ep1 - ep0) < 0.03, "elapsed advanced while paused: \(ep1 - ep0)")
    try peExpect(pauseRms < -45, "audio still audible during pause: \(pauseRms) dB")
    try peExpect(!renderer.isPlaying, "isPlaying must be false while paused")

    renderer.play()
    try await nap(500)
    let er1 = renderer.currentElapsedSeconds() ?? -1
    print(String(format: "E2E resume 0.5s: elapsed advanced %.3fs -> %.3fs", er1 - ep1, er1))
    try peExpect(er1 - ep1 > 0.32 && er1 - ep1 < 0.75, "resume advanced by wrong amount (must exclude paused 0.45s): \(er1 - ep1)")
    renderer.setManualListener(yawDegrees: 30)
    try await nap(60)
    try renderer.schedule(channels: chAdaptive, stereoBuffer: ambStereo, layout: .adaptive, offset: 2.5, completion: { })
    try peExpect(renderer.phaseActive, "phaseActive after seek reschedule")

    // 2. Seek offset 2.5s -> source segment [2.0, 4.0]s is 1200 Hz (not 440 Hz)
    let m2 = tap.mark()
    renderer.play()
    try await nap(500)
    let m3 = tap.mark()
    let eSeek = renderer.currentElapsedSeconds() ?? -1
    let pw = tap.powers(from: m2 + Int(0.12 * sr), to: m3, freqs: [440, 700, 1200])
    let topFreq = pw.max(by: { $0.value < $1.value })?.key ?? 0
    print(String(format: "E2E seek to 2.5s: elapsed=%.3f powers 440=%.6f 700=%.6f 1200=%.6f -> dominant %.0f Hz", eSeek, pw[440] ?? 0, pw[700] ?? 0, pw[1200] ?? 0, topFreq))
    try peExpect(eSeek > 0.3 && eSeek < 0.7, "seek elapsed out of range: \(eSeek)")
    try peExpect(topFreq == 1200, "seek to 2.5s must play 1200 Hz segment, got \(topFreq)")

    // 3. Natural completion fires exactly once
    let shortFrames = Int(rate * 1.0)
    let shortL = makeMono(shortFrames) { 0.25 * sin(2 * Double.pi * 660 * Double($0) / rate) }
    let shortR = makeMono(shortFrames) { 0.20 * sin(2 * Double.pi * 660 * Double($0) / rate) }
    let shortQuad = AVAudioPCMBuffer(pcmFormat: quadFmt, frameCapacity: AVAudioFrameCount(shortFrames))!
    shortQuad.frameLength = AVAudioFrameCount(shortFrames)
    let chShort = SpatialChannels(layout: .adaptive, buffers: [shortL, shortR], monoFormat: monoFmt, stereoBuffer: ambStereo, routed: [shortQuad])
    let boxC = PhaseCounter()
    try renderer.schedule(channels: chShort, stereoBuffer: ambStereo, layout: .adaptive, offset: 0, completion: { boxC.n += 1 })
    renderer.play()
    try await nap(1600)
    try peExpect(boxC.n == 1, "completion expected 1 after 1.0s clip + tail, got \(boxC.n)")
    try peExpect(!renderer.isPlaying, "isPlaying must be false after natural completion")
    try await nap(300)
    try peExpect(boxC.n == 1, "completion fired more than once: \(boxC.n)")
    print("E2E natural completion: callback count =", boxC.n, "isPlaying =", renderer.isPlaying)

    // 4. directStereo with PHASE
    var sDir = SpatialSettings.modeDefaults(.directStereo)
    sDir.enabled = true
    sDir.next.backend = .phase
    sDir.roomEnabledAcrossLayouts = false
    sDir.outputLimiter = false
    sDir.normalize()
    renderer.apply(sDir)
    try renderer.connect(layout: .directStereo, outputFormat: stereoFmt)
    let chDir = SpatialChannels(layout: .directStereo, buffers: [frontL, frontR], monoFormat: monoFmt, stereoBuffer: frontL)
    try renderer.schedule(channels: chDir, stereoBuffer: frontL, layout: .directStereo, offset: 0, completion: {})
    let d0 = tap.mark()
    renderer.play()
    try await nap(400)
    let d1 = tap.mark()
    let rmsDir = tap.rmsDb(from: d0 + Int(0.1 * sr), to: d1)
    try peExpect(renderer.phaseActive && rmsDir > -30, "directStereo PHASE playback failed (phaseActive=\(renderer.phaseActive), rms=\(rmsDir))")
    print(String(format: "E2E directStereo PHASE: rms=%.2f dB", rmsDir))

    // 5. Adaptive LCR (3 front mono buses) with PHASE
    var sLCR = s
    sLCR.primaryAmbientAlgorithm = .covarianceModel
    sLCR.next.independentCenter = true
    sLCR.next.centerAllocation = 0.4
    sLCR.normalize()
    try peExpect(sLCR.usesIndependentCenter, "LCR preconditions")
    renderer.apply(sLCR)
    try renderer.connect(layout: .adaptive, outputFormat: stereoFmt)
    let chLCR = SpatialChannels(layout: .adaptive, buffers: [frontL, frontR, frontC], monoFormat: monoFmt, stereoBuffer: ambStereo, routed: [quad])
    try renderer.schedule(channels: chLCR, stereoBuffer: ambStereo, layout: .adaptive, offset: 0, completion: {})
    let c0 = tap.mark()
    renderer.play()
    try await nap(400)
    let c1 = tap.mark()
    let rmsLCR = tap.rmsDb(from: c0 + Int(0.1 * sr), to: c1)
    try peExpect(renderer.phaseActive && rmsLCR > -30, "LCR PHASE playback failed (phaseActive=\(renderer.phaseActive), rms=\(rmsLCR))")
    print(String(format: "E2E LCR 3-front PHASE: rms=%.2f dB", rmsLCR))

    renderer.stop()
    renderer.disconnect()
    tap.cleanup()
    try await nap(200)

    let outAfter = peDefaultOut()
    let tapsAfter = peTapListCount()
    print("E2E default out after:", outAfter.name, "id=\(outAfter.id)", "rate=\(outAfter.rate)", "taps=\(tapsAfter)")
    try peExpect(outAfter.id == outBefore.id && abs(outAfter.rate - outBefore.rate) < 0.5, "default output device or sample rate changed")
    try peExpect(tapsAfter == tapsBefore, "system tap list leaked: before=\(tapsBefore) after=\(tapsAfter)")
    print("PASS PHASE product-path E2E (real-time SpatialRenderer -> PHASEEngine -> Process Tap PCM verified)")
}
