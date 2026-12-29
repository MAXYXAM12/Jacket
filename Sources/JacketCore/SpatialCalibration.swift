import AVFAudio
import CryptoKit
import MachO
import Foundation

// MARK: - Codable calibration report models (E2)

public struct SpatialDirectionBasisPoint: Codable, Equatable, Sendable {
    public var azimuthDeg: Double
    public var yawDeg: Double
    public var route: String
    public var ildDb: Double
    public var itdCrossCorrelationUs: Double?
    public var itdThresholdUs: Double?
    public var itdUncertaintyUs: Double?
    public var iacc: Double
    public var bandIldsDb: [Double]     // 4 bands: 200-500, 500-1250, 1250-3150, 3150-8000 Hz
    public var outputGainDb: Double
    public var combResidualDb: Double
    public var deepestNotchDb: Double
    public var spectrum: ProbeSpectrum? = nil
}

public struct SpatialPanningProbeRow: Codable, Equatable, Sendable {
    public var scheme: String
    public var topology: String         // pair2, three3, five5
    public var baseAngleDeg: Double
    public var targetAzimuthDeg: Double
    public var weights: [Double]
    public var measuredIldDb: Double
    public var equivalentAzimuthDeg: Double?
    public var azimuthErrorDeg: Double?
    public var combResidualDb: Double
    public var deepestNotchDb: Double
}

public struct SpatialPanningSchemeSummary: Codable, Equatable, Sendable {
    public var scheme: String
    public var topology: String
    public var baseAngleDeg: Double
    public var meanAbsAzimuthErrorDeg: Double
    public var maxAbsAzimuthErrorDeg: Double
    public var meanCombResidualDb: Double
    public var ildMonotonic: Bool
    public var weightTableDescription: String
    public var matchedTargets: Int = 0
    public var totalTargets: Int = 0
}

public struct SpatialFrontPannerComparison: Codable, Equatable, Sendable {
    public var legacyMeanCombDb: Double
    public var parametricMeanCombDb: Double
    public var legacyMeanAbsErrorDeg: Double
    public var parametricMeanAbsErrorDeg: Double
    public var legacyMeanEarlyIacc: Double
    public var parametricMeanEarlyIacc: Double
}

public struct SpatialDecorrelationRow: Codable, Equatable, Sendable {
    public var route: String            // bed, points2, diffuse4Legacy, diffuse4Parametric
    public var angleDeg: Double
    public var targetGammaIn: Double
    public var measuredInputIacc: Double
    public var outputIaccByBand: [Double] // 250, 500, 1k, 2k, 4k, 8k Hz centers
    public var fullBandIacc: Double
}

public struct SpatialExternalizationPoint: Codable, Equatable, Sendable {
    public var presetLabel: String
    public var distanceFactor: Double
    public var referenceDistanceMeters: Double
    public var rolloffFactor: Double
    public var reverbPresetRaw: String
    public var reverbLevelDb: Double
    public var sideReverbSend: Double
    public var directEnergyDb: Double
    public var drrDb: Double             // direct 0-5 ms energy / 5-640 ms reflected energy
    public var earlyToLateRatioDb: Double
    public var c80Db: Double
    public var rt60Seconds: Double?      // nil when Schroeder fit range < 10 dB
    public var lateIaccMid: Double
    public var lateInterauralImbalanceDb: Double
}

public struct SpatialCalibrationReport: Codable, Equatable, Sendable {
    public var schemaVersion = 3
    public var quick = false
    public var failedRenders = 0
    public var available: Bool
    public var unavailableReason: String?
    public var osBuild: String
    public var osVersion: String
    public var architecture: String
    public var backendRaw: String
    public var sampleRate: Double
    public var contextFingerprint: String
    public var createdAt: String
    public var directionBasis: [SpatialDirectionBasisPoint]
    public var panningRows: [SpatialPanningProbeRow]
    public var panningSummaries: [SpatialPanningSchemeSummary]
    public var frontPannerComparison: SpatialFrontPannerComparison?
    public var decorrelation: [SpatialDecorrelationRow]
    public var externalizationPoints: [SpatialExternalizationPoint]
    public var recommendedExternalization: [SpatialExternalizationPoint]
    public var octaveBandCentersHz: [Double]
    public var directionBandRangesHz: [[Double]]
    public var notes: [String]

    public static var linkedSDK: UInt32 {
        guard let h = _dyld_get_image_header(0), h.pointee.magic == MH_MAGIC_64 else { return 0 }
        var ptr = UnsafeRawPointer(h).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<h.pointee.ncmds {
            let command = ptr.load(as: load_command.self)
            if command.cmd == LC_BUILD_VERSION { return ptr.load(as: build_version_command.self).sdk }
            ptr = ptr.advanced(by: Int(command.cmdsize))
        }
        return 0
    }

    public static var hostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public static func contextKey(backend: SpatialBackend, sampleRate: Double, osBuild: String, quick: Bool = false) -> String {
        let raw = "spatial-calibration-v3|\(quick)|\(backend.rawValue)|\(sampleRate)|\(osBuild)|\(hostArchitecture)|\(linkedSDK)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct SpatialCalibrationRequest: Codable, Equatable, Sendable {
    public var backend: SpatialBackend = .hrtfHQ
    public var sampleRate: Double = 48_000
    public var quick: Bool = false
    public init(backend: SpatialBackend = .hrtfHQ, sampleRate: Double = 48_000, quick: Bool = false) {
        self.backend = backend; self.sampleRate = sampleRate; self.quick = quick
    }
}

public struct SpatialCalibrationJob: Codable, Sendable {
    public var request: SpatialCalibrationRequest
    public init(request: SpatialCalibrationRequest) { self.request = request }
}

/// Disk cache for full calibration reports. Only called explicitly (never in
/// audio callbacks or playback startup).
public final class SpatialCalibrationStore {
    public let directory: URL
    public init(directory: URL? = nil) {
        if let directory { self.directory = directory }
        else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = base.appendingPathComponent(JacketAppVariant.applicationSupportName + "/SpatialCalibration", isDirectory: true)
        }
    }
    public func save(_ report: SpatialCalibrationReport) throws {
        guard report.available, report.failedRenders == 0, !report.directionBasis.isEmpty,
              report.schemaVersion == 3, report.contextFingerprint.count == 64,
              report.contextFingerprint.allSatisfy(\.isHexDigit) else { throw SpatialBasisProbeError.render("incomplete calibration") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(report.contextFingerprint).json")
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        try enc.encode(report).write(to: url, options: .atomic)
    }
    public func load(fingerprint: String) -> SpatialCalibrationReport? {
        guard fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit) else { return nil }
        let url = directory.appendingPathComponent("\(fingerprint).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let report = try? JSONDecoder().decode(SpatialCalibrationReport.self, from: data),
              report.schemaVersion == 3, report.contextFingerprint == fingerprint,
              report.available, report.failedRenders == 0, !report.directionBasis.isEmpty,
              let backend = SpatialBackend(rawValue: report.backendRaw),
              SpatialCalibrationReport.contextKey(backend: backend, sampleRate: report.sampleRate,
                  osBuild: report.osBuild, quick: report.quick) == fingerprint else { return nil }
        return report
    }
}

// MARK: - MainActor offline Apple HRTF calibration engine

@MainActor
public enum SpatialCalibration {
    private static func makeMono(_ samples: [Float], rate: Double, length: Int) -> AVAudioPCMBuffer? {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(length)),
              let data = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(length)
        data[0].update(repeating: 0, count: length)
        let n = min(length, samples.count)
        for i in 0..<n { data[0][i] = samples[i] }
        return b
    }

    private static func makeStereo(_ l: [Float], _ r: [Float], rate: Double, length: Int) -> AVAudioPCMBuffer? {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(length)),
              let data = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(length)
        for c in 0..<2 {
            data[c].update(repeating: 0, count: length)
            let src = c == 0 ? l : r
            for i in 0..<min(length, src.count) { data[c][i] = src[i] }
        }
        return b
    }

    /// Render arbitrary pre-built channel planes through a fresh offline
    /// `SpatialRenderer` Apple graph (no output device or playback session).
    public static func render(front: [[Float]], stereo: ([Float], [Float])? = nil,
                              routed: [[Float]] = [], settings: SpatialSettings,
                              frames: Int, rate: Double, yawDeg: Double = 0) throws -> (left: [Double], right: [Double], evidence: String) {
        guard AppleCapabilities.spatialMixer else { throw SpatialBasisProbeError.unavailable }
        guard frames > 0, rate.isFinite, (8000...192000).contains(rate) else {
            throw SpatialBasisProbeError.invalidParameter("frame count or rate")
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            throw SpatialBasisProbeError.render("format")
        }
        var s = settings
        s.enabled = true
        s.next.backend = settings.next.backend
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = yawDeg
        s.normalize()

        let engine = AVAudioEngine()
        let renderer = SpatialRenderer(engine: engine)
        defer { renderer.stop(); engine.stop(); renderer.disconnect() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        renderer.apply(s)
        try renderer.connect(layout: s.layout, outputFormat: format)
        engine.prepare()
        try engine.start()

        var frontBuffers: [AVAudioPCMBuffer] = []
        for f in front {
            guard let b = makeMono(f, rate: rate, length: frames) else { throw SpatialBasisProbeError.render("front buffer") }
            frontBuffers.append(b)
        }
        let (stL, stR) = stereo ?? ([Float](repeating: 0, count: frames), [Float](repeating: 0, count: frames))
        guard let bed = makeStereo(stL, stR, rate: rate, length: frames) else {
            throw SpatialBasisProbeError.render("bed buffer")
        }
        var routedInputs = routed
        if s.layout == .adaptive && routedInputs.isEmpty {
            let r = s.effectiveAmbient
            let nodeCount = r == .points ? 2 : ((r == .diffuse || r == .multiband) ? 4 : 0)
            if nodeCount > 0 { routedInputs = (0..<nodeCount).map { _ in [Float](repeating: 0, count: frames) } }
        }
        var routedBuffers: [AVAudioPCMBuffer] = []
        for r in routedInputs {
            guard let b = makeMono(r, rate: rate, length: frames) else { throw SpatialBasisProbeError.render("routed buffer") }
            routedBuffers.append(b)
        }
        let channels = SpatialChannels(layout: s.layout, buffers: frontBuffers,
                                       monoFormat: monoFmt, stereoBuffer: bed, routed: routedBuffers)
        try renderer.schedule(channels: channels, stereoBuffer: bed, layout: s.layout, offset: 0, completion: {})
        renderer.play()
        renderer.setManualListener(yawDegrees: yawDeg)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else {
            throw SpatialBasisProbeError.render("out buffer")
        }
        var l: [Double] = [], r: [Double] = []
        l.reserveCapacity(frames); r.reserveCapacity(frames)
        while l.count < frames {
            let chunk = AVAudioFrameCount(min(2048, frames - l.count))
            guard try engine.renderOffline(chunk, to: out) == .success, out.frameLength == chunk,
                  let d = out.floatChannelData else {
                throw SpatialBasisProbeError.render("renderOffline failed")
            }
            for i in 0..<Int(out.frameLength) {
                let lv = Double(d[0][i]), rv = Double(d[1][i])
                guard lv.isFinite, rv.isFinite else { throw SpatialBasisProbeError.silent }
                l.append(lv); r.append(rv)
            }
        }
        return (l, r, renderer.graphEvidence)
    }

    /// Place a single dry mono stem at a known signed azimuth (negative = left)
    /// through Apple's HRTF HQ graph (used by E8 physical remix dataset builder).
    public static func renderMonoAtAzimuth(_ mono: [Float], azimuthDeg: Double, sampleRate: Double = 48_000,
                                           backend: SpatialBackend = .hrtfHQ, gain: Float = 1) throws -> (left: [Float], right: [Float]) {
        let tail = 16_384
        let frames = ((mono.count + tail + 2047)/2048)*2048
        var s = cleanSettings(layout: abs(azimuthDeg) <= 90 ? .directStereo : .adaptive, backend: backend)
        let scaled = mono.map { $0 * gain }
        if abs(azimuthDeg) <= 90 {
            s.sideAzimuthDeg = abs(azimuthDeg)
            s.normalize()
            var l = [Float](repeating: 0, count: frames), r = [Float](repeating: 0, count: frames)
            if azimuthDeg < 0 { for i in 0..<scaled.count { l[i] = scaled[i] } }
            else { for i in 0..<scaled.count { r[i] = scaled[i] } }
            let out = try render(front: [l, r], settings: s, frames: frames, rate: sampleRate)
            return (out.left.map(Float.init), out.right.map(Float.init))
        } else {
            s.layout = .adaptive
            s.next.ambient = .points
            s.next.ambientAngle = min(165, abs(azimuthDeg))
            s.normalize()
            var rl = [Float](repeating: 0, count: frames), rr = rl
            if azimuthDeg < 0 { rl = scaled } else { rr = scaled }
            let fl = [Float](repeating: 0, count: frames)
            let out = try render(front: [fl, fl], routed: [rl, rr], settings: s, frames: frames, rate: sampleRate)
            return (out.left.map(Float.init), out.right.map(Float.init))
        }
    }

    public static func cleanSettings(layout: SpatialLayout, backend: SpatialBackend) -> SpatialSettings {
        var s = SpatialSettings()
        s.enabled = true
        s.layout = layout
        s.next.backend = backend
        s.outputLimiter = false
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.next.lateEnabled = false
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = 0
        s.normalize()
        return s
    }

    private static func whiteNoise(count: Int, seed: UInt64, amplitude: Double = 1) -> [Double] {
        var state = seed &+ 1
        var out = [Double](repeating: 0, count: count)
        func nextU() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 11) & ((1 << 53) - 1)) / Double(1 << 53)
        }
        var i = 0
        while i < count {
            let u1 = max(1e-12, nextU()), u2 = nextU()
            let r = (-2*log(u1)).squareRoot(), th = 2*Double.pi*u2
            out[i] = amplitude*r*cos(th)
            if i + 1 < count { out[i + 1] = amplitude*r*sin(th) }
            i += 2
        }
        return out
    }

    private static func burstBuffer(count: Int, start: Int, length: Int, seed: UInt64, amplitude: Float = 0.15) -> [Float] {
        let n = whiteNoise(count: length, seed: seed, amplitude: Double(amplitude))
        var out = [Float](repeating: 0, count: count)
        for i in 0..<length where start + i < count {
            let fade = min(1.0, Double(i)/128.0, Double(length - i)/256.0)
            out[start + i] = Float(n[i]*max(0, fade))
        }
        return out
    }

    private static let bandEdges4: [(Double, Double)] = [(200, 500), (500, 1250), (1250, 3150), (3150, 8000)]
    private static let octaveCenters: [Double] = [250, 500, 1000, 2000, 4000, 8000]

    private static func bandIaccList(_ l: [Double], _ r: [Double], rate: Double, centers: [Double]) -> [Double] {
        centers.map { fc in
            let bl = SpatialSignalDSP.bandpass(l, centerHz: fc, q: 1.1, sampleRate: rate)
            let br = SpatialSignalDSP.bandpass(r, centerHz: fc, q: 1.1, sampleRate: rate)
            return SpatialSignalDSP.iacc(bl, br, maxLagSeconds: 0.001, sampleRate: rate)
        }
    }

    private static func equivalentAzimuth(fromIld ild: Double, basis: [SpatialDirectionBasisPoint]) -> Double? {
        SpatialProbePlan.inverseFrontILD(ild, points: basis.filter { $0.route == "front" && abs($0.yawDeg) < 0.01 }
            .map { ($0.azimuthDeg, $0.ildDb) })
    }

    /// Run full or quick spatial basis calibration. Never fabricates numbers:
    /// when Spatial Mixer is absent, returns `available = false` and empty arrays.
    public static func run(_ request: SpatialCalibrationRequest) -> SpatialCalibrationReport {
        let build = SpatialBasisProbe.currentOSBuild
        let fp = SpatialCalibrationReport.contextKey(backend: request.backend, sampleRate: request.sampleRate, osBuild: build, quick: request.quick)
        let stamp = ISO8601DateFormatter().string(from: Date())
        func empty(_ reason: String) -> SpatialCalibrationReport {
            SpatialCalibrationReport(quick: request.quick, available: false, unavailableReason: reason, osBuild: build,
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: SpatialCalibrationReport.hostArchitecture,
                backendRaw: request.backend.rawValue, sampleRate: request.sampleRate, contextFingerprint: fp,
                createdAt: stamp, directionBasis: [], panningRows: [], panningSummaries: [], frontPannerComparison: nil,
                decorrelation: [], externalizationPoints: [], recommendedExternalization: [],
                octaveBandCentersHz: octaveCenters, directionBandRangesHz: bandEdges4.map { [$0.0, $0.1] }, notes: [])
        }
        guard AppleCapabilities.spatialMixer else { return empty("系统未提供 Spatial Mixer，未执行 Apple HRTF 标定") }
        guard request.backend == .hrtfHQ || request.backend == .automatic else {
            return empty("空间基标定只支持 Apple HRTF HQ / Apple Auto，拒绝 PHASE")
        }
        guard SpatialProbePlan.rates.contains(request.sampleRate) else { return empty("不支持的测量采样率") }
        let rate = request.sampleRate
        let frames = 32_768, start = 8_192
        var notes: [String] = []
        var failures = 0
        func attempt(_ label: String, _ work: () throws -> (left: [Double], right: [Double], evidence: String)?) -> (left: [Double], right: [Double], evidence: String)? {
            do {
                guard let result = try work(), SpatialSignalDSP.energy(result.left) > 1e-20,
                      SpatialSignalDSP.energy(result.right) > 1e-20 else { throw SpatialBasisProbeError.silent }
                return result
            }
            catch { failures += 1; notes.append("标定渲染失败 [\(label)]: \(error)"); return nil }
        }

        // 1. Direction basis (-90...+90 step 5 plus side-rear points, plus yaw=0 only).
        let angles = SpatialProbePlan.angles(quick: request.quick)
        var basis: [SpatialDirectionBasisPoint] = []
        for az in angles {
            autoreleasepool {
                var s = cleanSettings(layout: abs(az) <= 90 ? .directStereo : .adaptive, backend: request.backend)
                var front = [[Float](repeating: 0, count: frames), [Float](repeating: 0, count: frames)]
                var routed = [[Float](repeating: 0, count: frames), [Float](repeating: 0, count: frames)]
                if abs(az) <= 90 {
                    s.sideAzimuthDeg = abs(az); s.normalize()
                    if az < 0 { front[0][start] = 0.25 } else { front[1][start] = 0.25 }
                } else {
                    s.layout = .adaptive; s.next.ambient = .points; s.next.ambientAngle = abs(az); s.normalize()
                    if az < 0 { routed[0][start] = 0.25 } else { routed[1][start] = 0.25 }
                }
                guard let res = attempt("direction az=\(az)", { try render(front: front, routed: abs(az) <= 90 ? [] : routed, settings: s, frames: frames, rate: rate) }) else { return }
                let wEnd = min(frames, start + Int(0.06*rate))
                let dl = Array(res.left[start..<wEnd]), dr = Array(res.right[start..<wEnd])
                let xUs = SpatialSignalDSP.itdMicroseconds(dl, dr, sampleRate: rate)
                let tUs = SpatialSignalDSP.thresholdITDMicroseconds(dl, dr, sampleRate: rate)
                let unc: Double? = (xUs != nil && tUs != nil) ? abs(xUs! - tUs!) : nil
                let iacc = SpatialSignalDSP.iacc(dl, dr, maxLagSeconds: 0.001, sampleRate: rate)
                guard let spectrum = ProbeSpectrum.measure(dl, dr, rate: rate, impulse: 0.25) else {
                    failures += 1
                    notes.append("方向频响未测得，方位 \(az)°")
                    return
                }
                let bandIld = spectrum.bandIldDb
                let gainDb = spectrum.gainDb
                let proxy = PostHRTFProxies.analyze(left: res.left, right: res.right, sampleRate: rate, impulseStartSample: start)
                basis.append(SpatialDirectionBasisPoint(
                    azimuthDeg: az, yawDeg: 0, route: abs(az) <= 90 ? "front" : "ambientPoint",
                    ildDb: SpatialSignalDSP.ildDb(dl, dr), itdCrossCorrelationUs: xUs, itdThresholdUs: tUs,
                    itdUncertaintyUs: unc, iacc: iacc, bandIldsDb: bandIld, outputGainDb: gainDb,
                    combResidualDb: proxy.combResidualDb, deepestNotchDb: proxy.deepestNotchDb, spectrum: spectrum))
            }
        }
        notes.append("方向基：ILD 为左减右 dB；ITD 互相关正号表示右耳延迟，同时给出 15% 阈值首达 ITD 与两者差作不确定度。")

        guard !basis.isEmpty else { return empty(notes.first ?? "未采集到有效方向响应") }
        // 2. Panning law combinations through real graph.
        var panRows: [SpatialPanningProbeRow] = []
        var panSummaries: [SpatialPanningSchemeSummary] = []
        struct Candidate {
            let scheme: String, topology: String
            let baseAngle: Double
            let busAngles: [Double] // front bus indices order positions (adaptive five: [-a, +a, 0, -a/2, +a/2])
            let weightFn: (Double) -> [Double]
            let label: String
        }
        func pairWeights(_ kind: String, target: Double, alpha: Double) -> [Double] {
            let u = min(1, max(0, (target + alpha)/(2*alpha))) // 0 left ... 1 right
            switch kind {
            case "线性份额":
                return [1 - u, u]
            case "恒定功率正弦":
                return [cos(.pi/2*u), sin(.pi/2*u)]
            case "正切定律":
                return SpatialProbePlan.pair(tangent: true, target: target, alpha: alpha)
            default:
                return [1 - u, u]
            }
        }
        var candidates: [Candidate] = []
        for alpha in (request.quick ? [30.0, 45.0] : [30.0, 45.0, 60.0]) {
            for scheme in ["线性份额", "恒定功率正弦", "正切定律"] {
                candidates.append(Candidate(scheme: scheme, topology: "pair2", baseAngle: alpha, busAngles: [-alpha, alpha],
                    weightFn: { target in pairWeights(scheme, target: target, alpha: alpha) },
                    label: "\(scheme) 双点 ±\(Int(alpha))°"))
            }
        }
        // 3-point and 5-point schemes at alpha=45 (pair topology uses adaptive five-front buses with silent unused buses).
        candidates.append(Candidate(scheme: "三向线性对", topology: "three3", baseAngle: 45, busAngles: [-45, 45, 0], weightFn: { target in
            SpatialProbePlan.three(target: target, alpha: 45)
        }, label: "三向线性 45°"))
        candidates.append(Candidate(scheme: "三向正弦", topology: "three3", baseAngle: 45, busAngles: [-45, 45, 0], weightFn: { target in
            // Bus angles order [-45, 45, 0] (left, right, center).
            let u = min(2, max(0, (target + 45)/45)) // 0 -> left, 1 -> center, 2 -> right
            if u <= 1 { let f = u; return [cos(.pi/2*f), 0, sin(.pi/2*f)] }
            let f = u - 1; return [0, sin(.pi/2*f), cos(.pi/2*f)]
        }, label: "三向正弦 45°"))
        candidates.append(Candidate(scheme: "五向恒定功率相邻对", topology: "five5", baseAngle: 45, busAngles: [-45, 45, 0, -22.5, 22.5], weightFn: { target in
            let sorted = [(-45.0, 0), (-22.5, 3), (0.0, 2), (22.5, 4), (45.0, 1)]
            for s in 0..<4 where target >= sorted[s].0 && target <= sorted[s+1].0 {
                let f = (target - sorted[s].0)/(sorted[s+1].0 - sorted[s].0)
                var w = [Double](repeating: 0, count: 5)
                w[sorted[s].1] = cos(.pi/2*f); w[sorted[s+1].1] = sin(.pi/2*f)
                return w
            }
            if target < -45 { return [1, 0, 0, 0, 0] }
            return [0, 1, 0, 0, 0]
        }, label: "五向恒定功率 45°"))
        candidates.append(Candidate(scheme: "FiveDirectionPrimary现有分配律", topology: "five5", baseAngle: 45, busAngles: [-45, 45, 0, -22.5, 22.5], weightFn: { target in
            let s = FiveDirectionPrimary.allocate(SIMD2(0.5, 0.5), pan: target/45.0, confidence: 0.95)
            // Sends fields farLeft/farRight map to outer L/R slots 0,1 in [-a,+a,0,-a/2,+a/2] order.
            return [s.farLeft, s.farRight, s.center, s.leftMid, s.rightMid]
        }, label: "现有五向分配律 45°"))

        // One shared topology settings for adaptive renders: fiveDirections=true gives 5 front buses [-a,+a,0,-a/2,+a/2]
        // plus 2 ambient points at +/-ambientAngle (silent here). Use bus indices mapped into that order.
        let frontOrderForTopology: (String) -> [Int] = { topo in
            // Returns bus indices in our weights order mapped to renderer's 5 front slots [L(-a),R(+a),C(0),inL(-a/2),inR(+a/2)]:
            // pair2 weights [L,R] -> slots [0,1]; three3 weights [L,R,C] -> [0,1,2]; five5 weights [L,R,C,inL,inR] -> [0,1,2,3,4].
            switch topo {
            case "pair2": return [0, 1]
            case "three3": return [0, 1, 2]
            default: return [0, 1, 2, 3, 4]
            }
        }

        let targetCount = request.quick ? 5 : 9
        for cand in candidates {
            autoreleasepool {
                let slotMap = frontOrderForTopology(cand.topology)
                var schemeRows: [SpatialPanningProbeRow] = []
                for ti in 0..<targetCount {
                    let frac = targetCount > 1 ? Double(ti)/Double(targetCount - 1) : 0.5
                    let targetAz = -cand.baseAngle*0.8 + frac*(1.6*cand.baseAngle)
                    let weights = cand.weightFn(targetAz)
                    guard weights.count == slotMap.count else { continue }
                    let noise = burstBuffer(count: frames, start: 2048, length: 12_288, seed: 7000, amplitude: 0.2)
                    var front = [[Float]](repeating: [Float](repeating: 0, count: frames), count: 5)
                    for j in 0..<weights.count where slotMap[j] < 5 {
                        let w = weights[j]
                        for i in 0..<noise.count { front[slotMap[j]][i] = noise[i]*Float(w) }
                    }
                    var s = cleanSettings(layout: .adaptive, backend: request.backend)
                    s.next.fiveDirections = true
                    s.sideAzimuthDeg = cand.baseAngle
                    s.next.ambient = .points
                    s.next.ambientAngle = 110
                    s.normalize()
                    guard let res = attempt("panning \(cand.scheme) target=\(targetAz)", { try render(front: front, settings: s, frames: frames, rate: rate) }) else { continue }
                    let wEnd = min(frames, 2048 + 16_384)
                    let ml = Array(res.left[2048..<wEnd]), mr = Array(res.right[2048..<wEnd])
                    let ild = SpatialSignalDSP.ildDb(ml, mr)
                    let eqAz = equivalentAzimuth(fromIld: ild, basis: basis)
                    let err = eqAz.map { $0 - targetAz }
                    let proxy = PostHRTFProxies.analyze(left: ml, right: mr, sampleRate: rate)
                    let row = SpatialPanningProbeRow(scheme: cand.scheme, topology: cand.topology,
                        baseAngleDeg: cand.baseAngle, targetAzimuthDeg: targetAz, weights: weights,
                        measuredIldDb: ild, equivalentAzimuthDeg: eqAz, azimuthErrorDeg: err,
                        combResidualDb: proxy.combResidualDb, deepestNotchDb: proxy.deepestNotchDb)
                    schemeRows.append(row); panRows.append(row)
                }
                guard !schemeRows.isEmpty else { return }
                let errs = schemeRows.compactMap(\.azimuthErrorDeg).map(abs)
                guard !errs.isEmpty else { notes.append(cand.label + " 无单值 ILD 对照，跳过排名"); return }
                let meanErr = errs.reduce(0, +)/Double(errs.count)
                let maxErr = errs.max() ?? 0
                let meanComb = schemeRows.map(\.combResidualDb).reduce(0, +)/Double(schemeRows.count)
                let ilds = schemeRows.map(\.measuredIldDb)
                // ILD should decrease as target moves left->right (negative slope) for every candidate pair? Verify monotonic non-increasing tolerance.
                var mono = true
                for i in 1..<ilds.count where ilds[i] - ilds[i-1] > 0.8 { mono = false }
                panSummaries.append(SpatialPanningSchemeSummary(scheme: cand.scheme, topology: cand.topology,
                    baseAngleDeg: cand.baseAngle, meanAbsAzimuthErrorDeg: meanErr, maxAbsAzimuthErrorDeg: maxErr,
                    meanCombResidualDb: meanComb, ildMonotonic: mono,
                    weightTableDescription: cand.label + "：目标方位扫描 [-0.8α, +0.8α]", matchedTargets: errs.count, totalTargets: targetCount))
            }
        }

        // FrontPanner end-to-end comparison (legacy vs parametricScene) rendered through 5-point HRTF graph.
        var pannerComparison: SpatialFrontPannerComparison? = nil
        if !request.quick {
            var legacyComb: [Double] = [], paraComb: [Double] = []
            var legacyErr: [Double] = [], paraErr: [Double] = []
            var legacyIacc: [Double] = [], paraIacc: [Double] = []
            let rateI = Int(rate), n = rateI
            for targetAz in stride(from: -24.0, through: 24.0, by: 8.0) {
                // Stereo input at exact tangent-law position between +-30° virtual pair.
                let tanRatio = tan(targetAz * .pi/180) / tan(30.0 * .pi/180)
                let stereoGainL = (1 - min(1, max(-1, tanRatio)))*0.5
                let stereoGainR = 1 - stereoGainL
                let noise = whiteNoise(count: n, seed: UInt64(91_000 + Int((targetAz + 40)*100)), amplitude: 0.2)
                let lIn = noise.map { Float($0*stereoGainL) }, rIn = noise.map { Float($0*stereoGainR) }
                func runPanner(parametric: Bool) -> [AVAudioPCMBuffer] {
                    let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
                    let buffers = (0..<5).map { _ in AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(n))! }
                    for b in buffers {
                        b.frameLength = AVAudioFrameCount(n)
                        b.floatChannelData![0].update(repeating: 0, count: n)
                    }
                    for i in 0..<n { buffers[0].floatChannelData![0][i] = lIn[i]; buffers[1].floatChannelData![0][i] = rIn[i] }
                    var panner = FrontPanner(rate: rate, parametricScene: parametric)
                    _ = panner.apply(buffers, 0..<n, cancelled: { false })
                    return buffers
                }
                var s = cleanSettings(layout: .adaptive, backend: request.backend)
                s.next.fiveDirections = true; s.sideAzimuthDeg = 30; s.next.ambient = .points; s.next.ambientAngle = 110; s.normalize()
                // Only compare targets resolved by both methods.
                var pair: [(comb: Double, error: Double, iacc: Double)] = []
                // (buses are independent signals here so single joint render equals linear sum of separate renders).
                for (isParam, bufs) in [(false, runPanner(parametric: false)), (true, runPanner(parametric: true))] {
                    let front = bufs.map { b -> [Float] in
                        Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
                    }
                    // Linear graph => joint render equals sum of per-bus renders when inputs occupy distinct buses.
                    guard let res = attempt("FrontPanner isParam=\(isParam) targetAz=\(targetAz)", { try render(front: front, settings: s, frames: n, rate: rate) }) else { continue }
                    let sumL = res.left, sumR = res.right
                    let comb = PostHRTFProxies.analyze(left: sumL, right: sumR, sampleRate: rate).combResidualDb
                    let ild = SpatialSignalDSP.ildDb(sumL, sumR)
                    guard let eq = equivalentAzimuth(fromIld: ild, basis: basis) else { continue }
                    let earlyEnd = min(n, 8192)
                    let iacc = SpatialSignalDSP.iacc(Array(sumL[0..<earlyEnd]), Array(sumR[0..<earlyEnd]), maxLagSeconds: 0.001, sampleRate: rate)
                    pair.append((comb, abs(eq - targetAz), iacc))
                }
                if pair.count == 2 {
                    legacyComb.append(pair[0].comb); legacyErr.append(pair[0].error); legacyIacc.append(pair[0].iacc)
                    paraComb.append(pair[1].comb); paraErr.append(pair[1].error); paraIacc.append(pair[1].iacc)
                }
            }
            if !legacyComb.isEmpty, !paraComb.isEmpty {
                pannerComparison = SpatialFrontPannerComparison(
                    legacyMeanCombDb: legacyComb.reduce(0, +)/Double(legacyComb.count),
                    parametricMeanCombDb: paraComb.reduce(0, +)/Double(paraComb.count),
                    legacyMeanAbsErrorDeg: legacyErr.reduce(0, +)/Double(legacyErr.count),
                    parametricMeanAbsErrorDeg: paraErr.reduce(0, +)/Double(paraErr.count),
                    legacyMeanEarlyIacc: legacyIacc.reduce(0, +)/Double(max(1, legacyIacc.count)),
                    parametricMeanEarlyIacc: paraIacc.reduce(0, +)/Double(max(1, paraIacc.count)))
            }
        }

        // 3. Decorrelation -> post-HRTF IACC.
        var decoRows: [SpatialDecorrelationRow] = []
        let decoLength = 28_672, decoStart = 4_096
        for gammaIn in (request.quick ? [0.0, 0.6, 1.0] : [-0.6, -0.3, 0.0, 0.3, 0.6, 0.85, 1.0]) {
            let n = decoLength - decoStart
            let n1 = whiteNoise(count: n, seed: UInt64(4_111 + Int((gammaIn + 1)*1000)), amplitude: 0.1)
            let n2 = whiteNoise(count: n, seed: UInt64(7_313 + Int((gammaIn + 1)*1000)), amplitude: 0.1)
            var lF = [Float](repeating: 0, count: decoLength), rF = [Float](repeating: 0, count: decoLength)
            for i in 0..<n {
                let l = n1[i], r = gammaIn*n1[i] + (max(0, 1 - gammaIn*gammaIn).squareRoot())*n2[i]
                lF[decoStart + i] = Float(l); rF[decoStart + i] = Float(r)
            }
            let inL = Array(lF[decoStart..<decoLength].map(Double.init))
            let inR = Array(rF[decoStart..<decoLength].map(Double.init))
            let inputIacc = SpatialSignalDSP.iacc(inL, inR, maxLagSeconds: 0.001, sampleRate: rate)
            let silentM = [Float](repeating: 0, count: decoLength)

            // (a) ambienceBed
            var sBed = cleanSettings(layout: .ambienceBed, backend: request.backend)
            sBed.layout = .ambienceBed; sBed.normalize()
            if let r = attempt("deco bed gamma=\(gammaIn)", { try render(front: [], stereo: (lF, rF), settings: sBed, frames: decoLength, rate: rate) }) {
                let bl = Array(r.left[decoStart..<decoLength]), br = Array(r.right[decoStart..<decoLength])
                decoRows.append(SpatialDecorrelationRow(route: "bed", angleDeg: 0, targetGammaIn: gammaIn,
                    measuredInputIacc: inputIacc, outputIaccByBand: bandIaccList(bl, br, rate: rate, centers: octaveCenters),
                    fullBandIacc: SpatialSignalDSP.iacc(bl, br, maxLagSeconds: 0.001, sampleRate: rate)))
            }
            // (b) point pair at +/-angle
            for ang in (request.quick ? [110.0] : [90.0, 110.0, 125.0]) {
                var sP = cleanSettings(layout: .adaptive, backend: request.backend)
                sP.next.ambient = .points; sP.next.ambientAngle = ang; sP.normalize()
                if let r = attempt("deco points2 ang=\(ang)", { try render(front: [silentM, silentM], routed: [lF, rF], settings: sP, frames: decoLength, rate: rate) }) {
                    let pl = Array(r.left[decoStart..<decoLength]), pr = Array(r.right[decoStart..<decoLength])
                    decoRows.append(SpatialDecorrelationRow(route: "points2", angleDeg: ang, targetGammaIn: gammaIn,
                        measuredInputIacc: inputIacc, outputIaccByBand: bandIaccList(pl, pr, rate: rate, centers: octaveCenters),
                        fullBandIacc: SpatialSignalDSP.iacc(pl, pr, maxLagSeconds: 0.001, sampleRate: rate)))
                }
            }
            // (c) diffuse4 through real SpatialScene.Mapper (legacy vs parametricScene)
            for isParam in [false, true] {
                var sM = cleanSettings(layout: .adaptive, backend: request.backend)
                sM.next.ambient = .diffuse; sM.next.ambientAngle = 110
                var cfgSettings = SpatialSettings()
                cfgSettings.layout = .adaptive
                cfgSettings.adaptiveAmbientBlend = 1
                cfgSettings.primaryAmbientAlgorithm = .covarianceModel
                cfgSettings.experiments.parametricScene = isParam
                cfgSettings.next.ambient = .diffuse
                cfgSettings.next.diffusionAmount = 0.8
                cfgSettings.normalize()
                let cfg = SpatialPrepConfig(settings: cfgSettings)
                if let pcm = makeStereo(lF, rF, rate: rate, length: decoLength),
                   let mapper = SpatialScene.Mapper(pcm, config: cfg) {
                    guard mapper.fill(0..<decoLength, cancelled: { false }) else {
                        failures += 1; notes.append("四向扩散信号生成失败"); continue
                    }
                    let routedArrays: [[Float]] = mapper.buffers.map { b in
                        guard let ptr = b.floatChannelData?[0] else { return [Float](repeating: 0, count: decoLength) }
                        return Array(UnsafeBufferPointer(start: ptr, count: decoLength))
                    }
                    if let r = attempt("deco diffuse4 isParam=\(isParam)", { try render(front: [silentM, silentM], routed: routedArrays, settings: sM, frames: decoLength, rate: rate) }) {
                        let pl = Array(r.left[decoStart..<decoLength]), pr = Array(r.right[decoStart..<decoLength])
                        decoRows.append(SpatialDecorrelationRow(route: isParam ? "diffuse4Parametric" : "diffuse4Legacy",
                            angleDeg: 110, targetGammaIn: gammaIn, measuredInputIacc: inputIacc,
                            outputIaccByBand: bandIaccList(pl, pr, rate: rate, centers: octaveCenters),
                            fullBandIacc: SpatialSignalDSP.iacc(pl, pr, maxLagSeconds: 0.001, sampleRate: rate)))
                    }
                }
            }
            let measured = decoRows.filter { $0.targetGammaIn == gammaIn }
            if measured.filter({ $0.route.hasPrefix("diffuse4") }).count != 2 {
                notes.append("四向扩散路径不完整，输入相关系数 " + String(gammaIn))
                if failures == 0 { failures += 1 }
            }
        }

        // 4. Distance / externalization grid and 3 recommended presets.
        var extPoints: [SpatialExternalizationPoint] = []
        struct ExtSpec {
            let label: String, distFactor: Double, refDist: Double, rolloff: Double
            let preset: SpatialReverbPreset, levelDb: Double, send: Double
        }
        var specs: [ExtSpec] = []
        let gridDist = request.quick ? [0.8, 1.4] : [0.6, 1.0, 1.5, 2.2]
        let gridRolloff = request.quick ? [0.4, 1.0] : [0.3, 0.8, 1.4]
        let gridReverb: [(SpatialReverbPreset, Double, Double)] = request.quick
            ? [(.mediumHall, -22, 0.25), (.largeHall, -12, 0.6)]
            : [(.smallRoom, -24, 0.1), (.smallRoom, -14, 0.2), (.mediumHall, -20, 0.35), (.mediumHall, -10, 0.55),
               (.largeHall, -14, 0.6), (.largeHall, -6, 0.85), (.cathedral, -8, 0.9), (.cathedral, 0, 1.0)]
        for df in gridDist {
            for ro in gridRolloff {
                for (pr, lv, send) in gridReverb {
                    specs.append(ExtSpec(label: "d\(df)_r\(ro)_\(pr.rawValue)_\(send)", distFactor: df,
                                         refDist: 1.5, rolloff: ro, preset: pr, levelDb: lv, send: send))
                }
            }
        }
        // Capture the full 640 ms energy window at every supported sample rate.
        let roomFrames = ((start + Int(0.75*rate) + 2047)/2048)*2048
        for spec in specs {
            autoreleasepool {
                var s = cleanSettings(layout: .adaptive, backend: request.backend)
                let frames = roomFrames
                s.sideAzimuthDeg = 30
                s.speakerRadiusMeters = 1.2*spec.distFactor
                s.distanceReferenceMeters = spec.refDist
                s.distanceRolloffFactor = spec.rolloff
                s.roomEnabledAcrossLayouts = true
                s.next.room = .apple
                s.next.lateEnabled = true
                s.erPreset = spec.preset
                s.lateLevelDb = spec.levelDb
                s.sideReverbBlend = spec.send
                s.centerReverbBlend = spec.send
                s.normalize()
                var fl = [Float](repeating: 0, count: frames), fr = fl
                fl[start] = 0.25; fr[start] = 0.25
                guard let res = attempt("externalization \(spec.label)", { try render(front: [fl, fr], settings: s, frames: frames, rate: rate) }) else { return }
                let l = res.left, r = res.right
                let winPeak = (start..<min(frames, start + 16_384)).map { max(abs(l[$0]), abs(r[$0])) }.max() ?? 0
                guard winPeak > 1e-6 else {
                    failures += 1; notes.append("房间响应过低 " + spec.label); return
                }
                var onset = start
                for i in start..<min(frames, start + 4_096) where max(abs(l[i]), abs(r[i])) >= winPeak*0.1 { onset = i; break }
                func energyBetween(_ aMs: Double, _ bMs: Double) -> Double {
                    let a = min(frames, max(0, onset + Int(aMs/1000*rate))), b = min(frames, max(0, onset + Int(bMs/1000*rate)))
                    guard b > a else { return 0 }
                    var sL = 0.0
                    for i in a..<b { sL += l[i]*l[i] + r[i]*r[i] }
                    return sL
                }
                let eDir = energyBetween(-0.5, 5), eEarly = energyBetween(5, 80), eLate = energyBetween(80, 640)
                guard eDir > 1e-20, eLate > 1e-20 else {
                    failures += 1; notes.append("缺少可测直达或晚场能量 " + spec.label); return
                }
                let drr = 10*log10(eDir/(eEarly + eLate))
                let earlyLate = 10*log10(max(1e-24, eEarly)/max(1e-24, eLate))
                let c80 = 10*log10(max(1e-24, eDir + eEarly)/max(1e-24, eLate))
                // Schroeder backward energy integration for RT60 fit on [-5, -25] dB.
                let tailEnd = min(frames, onset + Int(0.6*rate))
                var back = [Double](repeating: 0, count: max(0, tailEnd - onset))
                var acc = 0.0
                if !back.isEmpty {
                    for i in stride(from: back.count - 1, through: 0, by: -1) {
                        let idx = onset + i
                        acc += l[idx]*l[idx] + r[idx]*r[idx]
                        back[i] = acc
                    }
                }
                let e0 = back.first ?? 0
                var times = [Double](), levels = [Double]()
                for i in stride(from: 0, to: back.count, by: max(1, Int(0.005*rate))) where e0 > 0 {
                    let db = 10*log10(max(1e-30, back[i]/e0))
                    if db <= -5 && db >= -25 {
                        times.append(Double(i)/rate); levels.append(db)
                    }
                }
                var rt60: Double? = nil
                if times.count >= 8, let tLast = times.last, let tFirst = times.first, tLast - tFirst >= 0.05 {
                    let mt = times.reduce(0, +)/Double(times.count), ml = levels.reduce(0, +)/Double(levels.count)
                    var num = 0.0, den = 0.0
                    for i in times.indices { num += (times[i] - mt)*(levels[i] - ml); den += (times[i] - mt)*(times[i] - mt) }
                    if den > 1e-12 {
                        let slope = num/den
                        if slope < -1 { rt60 = min(12, -60/slope) }
                    }
                }
                let lateStart = min(frames, onset + Int(0.08*rate)), lateEnd = min(frames, onset + Int(0.35*rate))
                let ll = lateEnd > lateStart ? Array(l[lateStart..<lateEnd]) : []
                let lr = lateEnd > lateStart ? Array(r[lateStart..<lateEnd]) : []
                let lateIacc = SpatialSignalDSP.iacc(
                    SpatialSignalDSP.bandpass(ll, centerHz: 1500, q: 0.7, sampleRate: rate),
                    SpatialSignalDSP.bandpass(lr, centerHz: 1500, q: 0.7, sampleRate: rate),
                    maxLagSeconds: 0.001, sampleRate: rate)
                let lateImb = SpatialSignalDSP.ildDb(ll, lr)
                extPoints.append(SpatialExternalizationPoint(presetLabel: spec.label,
                    distanceFactor: spec.distFactor, referenceDistanceMeters: spec.refDist,
                    rolloffFactor: spec.rolloff, reverbPresetRaw: spec.preset.rawValue,
                    reverbLevelDb: spec.levelDb, sideReverbSend: spec.send,
                    directEnergyDb: 10*log10(max(1e-24, eDir)), drrDb: drr, earlyToLateRatioDb: earlyLate,
                    c80Db: c80, rt60Seconds: rt60, lateIaccMid: lateIacc, lateInterauralImbalanceDb: lateImb))
            }
        }

        // Recommended presets: select measured candidate closest to documented target profile.
        // Derive three profile targets from measured DRR quantiles on this system
        // (p85 high-DRR, median, p15 low-DRR) so presets are distinct and span the
        // actual achievable externalization range of the Apple graph.
        struct ProfileTarget { let name: String; let drr: Double; let c80: Double; let lateIacc: Double; let rt: Double }
        let sortedDRR = extPoints.map(\.drrDb).sorted()
        let sortedC80 = extPoints.map(\.c80Db).sorted()
        func quantile(_ q: Double, _ values: [Double]) -> Double {
            guard !values.isEmpty else { return 10 }
            let pos = q*Double(values.count - 1)
            let i = Int(pos.rounded(.down))
            return values[i] + (pos - Double(i)) * (values[min(i+1,values.count-1)] - values[i])
        }
        let profiles: [ProfileTarget]
        if sortedDRR.count >= 6 {
            profiles = [
                ProfileTarget(name: "近场监听（高直达声、低晚场扩散）", drr: quantile(0.85, sortedDRR), c80: quantile(0.85, sortedC80), lateIacc: 0.2, rt: 0.4),
                ProfileTarget(name: "自然外化（中等 DRR 与自然厅堂衰减）", drr: quantile(0.5, sortedDRR), c80: quantile(0.5, sortedC80), lateIacc: 0.4, rt: 0.9),
                ProfileTarget(name: "远景厅堂（深远湿声与长混响）", drr: quantile(0.15, sortedDRR), c80: quantile(0.15, sortedC80), lateIacc: 0.6, rt: 2.2)
            ]
        } else {
            profiles = [
                ProfileTarget(name: "近场监听（高直达声、低晚场扩散）", drr: 14, c80: 8, lateIacc: 0.25, rt: 0.35),
                ProfileTarget(name: "自然外化（中等 DRR 与自然厅堂衰减）", drr: 4, c80: 1.5, lateIacc: 0.42, rt: 0.9),
                ProfileTarget(name: "远景厅堂（深远湿声与长混响）", drr: -3, c80: -4, lateIacc: 0.55, rt: 2.4)
            ]
        }
        var recommended: [SpatialExternalizationPoint] = []
        var usedLabels = Set<String>()
        for p in profiles {
            var best: (row: SpatialExternalizationPoint, cost: Double)? = nil
            for row in extPoints where !usedLabels.contains(row.presetLabel) {
                // Penalize missing RT60 fit by a fixed penalty instead of target substitution.
                let rtPenalty = row.rt60Seconds.map { pow(($0 - p.rt)/max(0.4, p.rt), 2) } ?? 2.5
                let cost = pow((row.drrDb - p.drr)/8, 2) + pow((row.c80Db - p.c80)/8, 2)
                    + pow((row.lateIaccMid - p.lateIacc)/0.25, 2) + rtPenalty
                if best == nil || cost < best!.cost { best = (row, cost) }
            }
            if var row = best?.row {
                usedLabels.insert(row.presetLabel)
                row.presetLabel = p.name
                recommended.append(row)
            }
        }
        notes.append("外部化指标：DRR 为窗口估计，首达前 0.5 至后 5 ms 能量 / 5–640 ms 能量；C80 以 80 ms 分界近似；RT60 由 Schroeder 后向积分 [-5,-25] dB 区间线性拟合，区间不足时返回空值。")
        if request.quick { notes.append("当前为 quick 模式，未执行完整 FrontPanner 5 路逐总线对比。") }

        return SpatialCalibrationReport(
            quick: request.quick, failedRenders: failures, available: true, unavailableReason: nil, osBuild: build,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: SpatialCalibrationReport.hostArchitecture,
            backendRaw: request.backend.rawValue, sampleRate: rate, contextFingerprint: fp, createdAt: stamp,
            directionBasis: basis, panningRows: panRows, panningSummaries: panSummaries,
            frontPannerComparison: pannerComparison, decorrelation: decoRows,
            externalizationPoints: extPoints, recommendedExternalization: recommended,
            octaveBandCentersHz: octaveCenters, directionBandRangesHz: bandEdges4.map { [$0.0, $0.1] }, notes: notes)
    }

    /// Simulate a head yaw trajectory on a static source through `SpatialRenderer`
    /// by stepping manual listener yaw between fixed offline render blocks.
    /// Returns per-step ITD/ILD and RMSE against the static direction basis curve.
    public static func headMotionTrackingProbe(azimuthDeg: Double, durationSeconds: Double,
                                               yawTrajectory: (Double) -> Double,
                                               sampleRate: Double = 48_000,
                                               blockFrames: Int = 480) throws -> (timesSeconds: [Double], ildDb: [Double], itdUs: [Double], ildRmseDb: Double) {
        guard AppleCapabilities.spatialMixer else { throw SpatialBasisProbeError.unavailable }
        let rate = sampleRate
        guard (1...2048).contains(blockFrames), (8000...192000).contains(rate),
              durationSeconds > 0, durationSeconds <= 60, abs(azimuthDeg) <= 90 else {
            throw SpatialBasisProbeError.invalidParameter("head motion grid")
        }
        let frames = max(blockFrames, Int(durationSeconds*rate/Double(blockFrames))*blockFrames)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            throw SpatialBasisProbeError.render("format")
        }
        var s = cleanSettings(layout: .directStereo, backend: .hrtfHQ)
        s.sideAzimuthDeg = abs(azimuthDeg); s.normalize()
        let engine = AVAudioEngine()
        let renderer = SpatialRenderer(engine: engine)
        defer { renderer.stop(); engine.stop(); renderer.disconnect() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        renderer.apply(s)
        try renderer.connect(layout: s.layout, outputFormat: format)
        engine.prepare(); try engine.start()
        // Continuous noise source on the source's side bus.
        let noise = whiteNoise(count: frames, seed: 55_123, amplitude: 0.15).map(Float.init)
        var lBuf = [Float](repeating: 0, count: frames), rBuf = lBuf
        if azimuthDeg < 0 { lBuf = noise } else { rBuf = noise }
        guard let left = makeMono(lBuf, rate: rate, length: frames), let right = makeMono(rBuf, rate: rate, length: frames) else {
            throw SpatialBasisProbeError.render("mono")
        }
        guard let bed = makeStereo([], [], rate: rate, length: frames) else { throw SpatialBasisProbeError.render("bed") }
        let ch = SpatialChannels(layout: .directStereo, buffers: [left, right], monoFormat: monoFmt, stereoBuffer: bed, routed: [])
        try renderer.schedule(channels: ch, stereoBuffer: bed, layout: s.layout, offset: 0, completion: {})
        renderer.play()
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(blockFrames)) else {
            throw SpatialBasisProbeError.render("out")
        }
        var times: [Double] = [], ilds: [Double] = [], itds: [Double] = []
        // Scoped to one trajectory, rate and renderer. Keep fractional angles.
        var controls: [Double: Double] = [:]
        var sqErr = 0.0
        let totalBlocks = frames/blockFrames
        for b in 0..<totalBlocks {
            let tMid = Double(b*blockFrames + blockFrames/2)/rate
            let yaw = yawTrajectory(tMid)
            let relAz = azimuthDeg - yaw
            guard abs(yaw) <= 180, abs(relAz) <= 90 else {
                throw SpatialBasisProbeError.invalidParameter("trajectory outside front reference")
            }
            renderer.setManualListener(yawDegrees: yaw)
            guard try engine.renderOffline(AVAudioFrameCount(blockFrames), to: out) == .success, let d = out.floatChannelData else {
                throw SpatialBasisProbeError.render("offline step")
            }
            let ol = (0..<Int(out.frameLength)).map { Double(d[0][$0]) }, or = (0..<Int(out.frameLength)).map { Double(d[1][$0]) }
            // Reference ILD is measured from static renders at the relative azimuth (never approximated).
            let expectedIld: Double
            if let value = controls[relAz] { expectedIld = value }
            else {
                expectedIld = try measuredStaticIld(relativeAzimuth: relAz, sampleRate: rate)
                controls[relAz] = expectedIld
            }
            let ild = SpatialSignalDSP.ildDb(ol, or)
            times.append(tMid); ilds.append(ild); itds.append(SpatialSignalDSP.itdMicroseconds(ol, or, sampleRate: rate) ?? 0)
            sqErr += (ild - expectedIld)*(ild - expectedIld)
        }
        return (times, ilds, itds, sqrt(sqErr/Double(max(1, totalBlocks))))
    }

    private static func measuredStaticIld(relativeAzimuth: Double, sampleRate: Double) throws -> Double {
        let az = relativeAzimuth
        let frames = 16_384, start = 4_096
        var s = cleanSettings(layout: .directStereo, backend: .hrtfHQ)
        s.sideAzimuthDeg = abs(az); s.normalize()
        var l = [Float](repeating: 0, count: frames), r = l
        if az < 0 { l[start] = 0.25 } else { r[start] = 0.25 }
        let res = try render(front: [l, r], settings: s, frames: frames, rate: sampleRate)
        let wEnd = min(frames, start + Int(0.05*sampleRate))
        let ild = SpatialSignalDSP.ildDb(Array(res.left[start..<wEnd]), Array(res.right[start..<wEnd]))
        return ild
    }
}
