import AVFAudio
import Darwin
import Foundation

/// One black-box directional probe of Apple's HRTF (or Auto) through Jacket's
/// real `SpatialRenderer` graph. Offline manual rendering only: no physical
/// output device, Hog ownership, camera or head tracker is touched.
///
/// Scope boundary: only `.hrtfHQ` and `.automatic` are accepted. `.phase` is
/// rejected explicitly rather than silently substituted, and custom HRIR/BRIR
/// convolution is never part of this basis probe.
public struct SpatialBasisRequest: Codable, Equatable, Hashable, Sendable {
    public enum Route: String, Codable, Hashable, Sendable {
        case front, ambientPoint
    }

    public var backend: SpatialBackend
    public var sampleRate: Double
    /// Signed node azimuth in degrees; negative = left of straight ahead.
    public var azimuthDeg: Double
    /// Manual listener yaw passed to `SpatialRenderer.setManualListener`.
    public var yawDeg: Double
    public var route: Route
    public var limiterEnabled: Bool
    public var impulseAmplitude: Double

    public init(backend: SpatialBackend = .hrtfHQ, sampleRate: Double = 48_000,
                azimuthDeg: Double, yawDeg: Double = 0, route: Route? = nil,
                limiterEnabled: Bool = false,
                impulseAmplitude: Double = pow(10, -12.0 / 20)) {
        self.backend = backend
        self.sampleRate = sampleRate
        self.azimuthDeg = azimuthDeg
        self.yawDeg = yawDeg
        self.route = route ?? (abs(azimuthDeg) > 90 ? .ambientPoint : .front)
        self.limiterEnabled = limiterEnabled
        self.impulseAmplitude = impulseAmplitude
    }

    public func validate() throws {
        guard backend == .hrtfHQ || backend == .automatic else {
            throw SpatialBasisProbeError.unsupportedBackend(backend.rawValue)
        }
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 192_000 else {
            throw SpatialBasisProbeError.invalidParameter("sampleRate \(sampleRate)")
        }
        guard azimuthDeg.isFinite, abs(azimuthDeg) <= 165 else {
            throw SpatialBasisProbeError.invalidParameter("azimuthDeg \(azimuthDeg)")
        }
        guard yawDeg.isFinite, abs(yawDeg) <= 180 else {
            throw SpatialBasisProbeError.invalidParameter("yawDeg \(yawDeg)")
        }
        guard impulseAmplitude.isFinite, impulseAmplitude > 0, impulseAmplitude <= 1 else {
            throw SpatialBasisProbeError.invalidParameter("impulseAmplitude \(impulseAmplitude)")
        }
        switch route {
        case .front where abs(azimuthDeg) <= 90:
            break
        case .ambientPoint where abs(azimuthDeg) >= 90 && abs(azimuthDeg) <= 165 && abs(azimuthDeg) > 0:
            break
        default:
            throw SpatialBasisProbeError.invalidParameter("route \(route.rawValue) cannot place \(azimuthDeg)°")
        }
    }
}

/// Self-describing snapshot of every render-relevant parameter for a probe row.
/// Unrelated `SpatialSettings` fields are intentionally excluded so cache keys
/// do not miss on edits that cannot change the measured PCM.
public struct SpatialBasisContext: Codable, Equatable, Hashable, Sendable {
    public var schemaVersion = 1
    public var requestedBackend: String
    public var effectiveBackend: String
    public var rendererLabel: String
    public var sampleRate: Double
    public var layout: String
    public var route: String
    public var placedAzimuthDeg: Double
    public var yawDeg: Double
    public var limiterEnabled: Bool
    public var speakerRadiusMeters: Double
    public var sideDistanceFactor: Double
    public var sideElevationMeters: Double
    public var distanceReferenceMeters: Double
    public var distanceRolloffFactor: Double
    public var osBuild: String

    /// Canonical, key-sorted JSON representation; identical for identical bits.
    public func fingerprint() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "encoding-error" }
        return String(decoding: data, as: UTF8.self)
    }
}

public struct SpatialBasisSample: Codable, Equatable, Sendable {
    public var request: SpatialBasisRequest
    public var context: SpatialBasisContext
    public var graphEvidence: String
    public var frontNodeCount: Int
    public var ambientPointNodeCount: Int
    public var mirrorPathCount: Int
    public var latePointNodeCount: Int
    public var peakAbs: Double
    public var peakDbFS: Double
    public var truePeakDbTP: Double
    public var nonSilent: Bool
    /// Positive = right ear delayed (source on the left), per `BinauralMetrics`.
    public var itdMicroseconds: Double?
    /// Left minus right in dB; positive = louder in left ear.
    public var ildDb: Double
    public var iacc: Double
    /// First sample reaching 5% of peak, relative to impulse placement.
    public var onsetMilliseconds: Double?
    /// Energy in the 5 ms onset window vs the following 40 ms, in dB.
    public var directToTailRatioDb: Double?
    public var spectrum: ProbeSpectrum? = nil
}

public struct SpatialBasisFailure: Codable, Equatable, Sendable {
    public var request: SpatialBasisRequest
    public var message: String
}

public struct SpatialBasisScanReport: Codable, Equatable, Sendable {
    public var schemaVersion = 2
    public var spatialMixerAvailable: Bool
    public var unavailableReason: String?
    public var osVersion: String
    public var osBuild: String
    public var samples: [SpatialBasisSample]
    public var errors: [SpatialBasisFailure]
    public var yawControls: [SpatialBasisSample]? = nil
    public var yawControlErrors: [SpatialBasisFailure]? = nil
}

public enum SpatialBasisProbeError: Error, Equatable, CustomStringConvertible {
    case unavailable
    case unsupportedBackend(String)
    case invalidParameter(String)
    case render(String)
    case silent

    public var description: String {
        switch self {
        case .unavailable: return "当前系统未提供 Spatial Mixer，未生成任何空间基测量"
        case .unsupportedBackend(let name): return "空间基探针仅支持 HRTF HQ / Apple Auto，拒绝后端 \(name)"
        case .invalidParameter(let what): return "探针参数越界：\(what)"
        case .render(let what): return "离线手动渲染失败：\(what)"
        case .silent: return "离线渲染输出静音或非有限值"
        }
    }
}

public struct SpatialBasisScanJob: Codable, Sendable {
    public var requests: [SpatialBasisRequest]
    public var baseSettings: SpatialSettings?

    public init(requests: [SpatialBasisRequest], baseSettings: SpatialSettings? = nil) {
        self.requests = requests
        self.baseSettings = baseSettings
    }
}

@MainActor
public enum SpatialBasisProbe {
    public nonisolated static var currentOSBuild: String {
        var size: Int = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return String(cString: buffer)
    }

    /// Derive a clean renderer-only `SpatialSettings` from `base`. Caller's
    /// value is never mutated; P/A, room, rays and tracking cannot leak into
    /// the measured graph. Geometry/attenuation fields come from `base` so
    /// custom user distance scaling is honestly captured in the context.
    public nonisolated static func makeSettings(for request: SpatialBasisRequest,
                                    base: SpatialSettings = SpatialSettings()) throws -> SpatialSettings {
        try request.validate()
        var s = base
        s.enabled = true
        s.next.backend = request.backend
        s.outputLimiter = request.limiterEnabled
        s.roomEnabledAcrossLayouts = false
        s.erEnabled = false
        s.next.lateEnabled = false
        s.next.room = .jacket
        s.trackingEnabled = false
        s.manualYawEnabled = true
        s.manualYawDeg = request.yawDeg
        s.next.fiveDirections = false
        s.next.independentCenter = false
        switch request.route {
        case .front:
            s.layout = .directStereo
            s.sideAzimuthDeg = abs(request.azimuthDeg)
        case .ambientPoint:
            s.layout = .adaptive
            s.adaptiveAmbientBlend = 1
            s.primaryAmbientAlgorithm = .covarianceModel
            s.next.ambient = .points
            s.next.ambientAngle = abs(request.azimuthDeg)
        }
        s.normalize()
        return s
    }

    public nonisolated static func makeContext(for request: SpatialBasisRequest,
                                   settings: SpatialSettings,
                                   placedAzimuthDeg: Double,
                                   osBuild: String = currentOSBuild) -> SpatialBasisContext {
        SpatialBasisContext(
            requestedBackend: request.backend.rawValue,
            effectiveBackend: settings.effectiveBackend.rawValue,
            rendererLabel: settings.effectiveBackend == .automatic ? "Apple Auto" : "HRTF HQ",
            sampleRate: request.sampleRate,
            layout: settings.layout.rawValue,
            route: request.route.rawValue,
            placedAzimuthDeg: placedAzimuthDeg,
            yawDeg: request.yawDeg,
            limiterEnabled: settings.outputLimiter,
            speakerRadiusMeters: settings.speakerRadiusMeters,
            sideDistanceFactor: settings.sideDistanceFactor,
            sideElevationMeters: settings.sideElevationMeters,
            distanceReferenceMeters: settings.distanceReferenceMeters,
            distanceRolloffFactor: settings.distanceRolloffFactor,
            osBuild: osBuild
        )
    }

    public static func measure(_ request: SpatialBasisRequest,
                               baseSettings: SpatialSettings = SpatialSettings(),
                               osBuild: String = currentOSBuild) throws -> SpatialBasisSample {
        try request.validate()
        guard AppleCapabilities.spatialMixer else { throw SpatialBasisProbeError.unavailable }
        let s = try makeSettings(for: request, base: baseSettings)
        let rate = request.sampleRate
        let format = AudioPipeline.makeOutputFormat(targetSampleRate: rate)
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw SpatialBasisProbeError.render("mono format")
        }
        let count = 16_384
        let start = 8_192
        func make(_ f: AVAudioFormat) throws -> AVAudioPCMBuffer {
            guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(count)) else {
                throw SpatialBasisProbeError.render("buffer allocation")
            }
            b.frameLength = b.frameCapacity
            for ch in 0..<Int(f.channelCount) { b.floatChannelData![ch].update(repeating: 0, count: count) }
            return b
        }

        let impulse = Float(request.impulseAmplitude)
        let left = try make(mono), right = try make(mono)
        let placedAzimuth: Double
        var channels: SpatialChannels
        let bed = try make(format)
        switch request.route {
        case .front:
            // frontAzimuths is [-sideAzimuthDeg, +sideAzimuthDeg]; leftPlayer
            // reads buffers[0] and rightPlayer reads buffers[1].
            let side = request.azimuthDeg < 0
            (side ? left : right).floatChannelData![0][start] = impulse
            placedAzimuth = side ? -s.sideAzimuthDeg : s.sideAzimuthDeg
            channels = SpatialChannels(layout: .directStereo, buffers: [left, right],
                                       monoFormat: mono, stereoBuffer: bed, routed: [])
        case .ambientPoint:
            // adaptive .points schedules routed[0] -> ambientNodes[0] (-angle)
            // and routed[1] -> ambientNodes[1] (+angle).
            let rearLeft = try make(mono), rearRight = try make(mono)
            (request.azimuthDeg < 0 ? rearLeft : rearRight).floatChannelData![0][start] = impulse
            placedAzimuth = request.azimuthDeg < 0 ? s.ambientPointAzimuth(0) : s.ambientPointAzimuth(1)
            channels = SpatialChannels(layout: .adaptive, buffers: [left, right],
                                       monoFormat: mono, stereoBuffer: bed, routed: [rearLeft, rearRight])
        }
        guard abs(placedAzimuth - request.azimuthDeg) < 1e-9 else {
            throw SpatialBasisProbeError.invalidParameter("placed azimuth \(placedAzimuth) != \(request.azimuthDeg)")
        }

        let engine = AVAudioEngine()
        let renderer = SpatialRenderer(engine: engine)
        defer { renderer.stop(); engine.stop(); renderer.disconnect() }
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
            renderer.apply(s)
            try renderer.connect(layout: s.layout, outputFormat: format)
            engine.prepare()
            try engine.start()
            try renderer.schedule(channels: channels, stereoBuffer: bed, layout: s.layout, offset: 0, completion: {})
            renderer.play()
            renderer.setManualListener(yawDegrees: request.yawDeg)
        } catch {
            throw SpatialBasisProbeError.render(String(describing: error))
        }

        guard renderer.isConnected, !renderer.phaseActive else {
            throw SpatialBasisProbeError.render("expected Apple environment graph, got \(renderer.graphEvidence)")
        }
        let evidence = renderer.graphEvidence
        let context = makeContext(for: request, settings: s, placedAzimuthDeg: placedAzimuth, osBuild: osBuild)
        let expectedLabel = context.rendererLabel
        guard abs(Double(renderer.listenerYawDegrees) - request.yawDeg) < 0.01,
              evidence.contains(expectedLabel),
              evidence.contains(request.limiterEnabled ? "Apple Peak Limiter" : "无后级限幅") else {
            throw SpatialBasisProbeError.render("graph state mismatch: \(evidence), yaw \(renderer.listenerYawDegrees)")
        }

        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048) else {
            throw SpatialBasisProbeError.render("output buffer")
        }
        var l = [Double](), r = [Double]()
        l.reserveCapacity(count); r.reserveCapacity(count)
        for _ in 0..<(count / 2048) {
            let status = try engine.renderOffline(2048, to: out)
            guard status == .success, out.frameLength == 2048,
                  let data = out.floatChannelData else {
                throw SpatialBasisProbeError.render("renderOffline status \(status.rawValue)")
            }
            for i in 0..<Int(out.frameLength) {
                let lv = Double(data[0][i]), rv = Double(data[1][i])
                guard lv.isFinite, rv.isFinite else { throw SpatialBasisProbeError.silent }
                l.append(lv); r.append(rv)
            }
        }

        let peak = zip(l, r).map { max(abs($0), abs($1)) }.max() ?? 0
        guard peak.isFinite, peak > 1e-6, let metrics = BinauralMetrics.measure(left: l, right: r, sampleRate: rate) else {
            throw SpatialBasisProbeError.silent
        }
        var meterL = TruePeakMeter(), meterR = TruePeakMeter()
        meterL.append(l); meterR.append(r)
        let truePeakDb = 20 * log10(max(meterL.finishedPeak(), meterR.finishedPeak()))

        var onsetIndex: Int?
        if let first = (0..<count).first(where: { max(abs(l[$0]), abs(r[$0])) >= peak * 0.05 }) {
            onsetIndex = first
        }
        var onsetMs: Double?
        var directTailDb: Double?
        if let onset = onsetIndex {
            onsetMs = Double(onset - start) / rate * 1000
            let directEnd = min(count, onset + Int(0.005 * rate))
            let tailEnd = min(count, directEnd + Int(0.04 * rate))
            var directEnergy = 0.0, tailEnergy = 0.0
            for i in onset..<directEnd { directEnergy += l[i] * l[i] + r[i] * r[i] }
            for i in directEnd..<tailEnd { tailEnergy += l[i] * l[i] + r[i] * r[i] }
            if directEnergy > 0 && tailEnergy >= 0 {
                directTailDb = 10 * log10(directEnergy / max(tailEnergy, 1e-15))
            }
        }

        let counts = renderer.topologyCounts
        return SpatialBasisSample(
            request: request, context: context, graphEvidence: evidence,
            frontNodeCount: counts.front,
            ambientPointNodeCount: counts.ambientPoints,
            mirrorPathCount: counts.mirrors,
            latePointNodeCount: counts.latePoints,
            peakAbs: peak, peakDbFS: 20 * log10(peak), truePeakDbTP: truePeakDb,
            nonSilent: peak > 1e-6,
            itdMicroseconds: metrics.itdSeconds.map { $0 * 1e6 },
            ildDb: metrics.ildDb, iacc: metrics.iacc,
            onsetMilliseconds: onsetMs, directToTailRatioDb: directTailDb,
            spectrum: ProbeSpectrum.measure(l, r, rate: rate, impulse: Double(impulse))
        )
    }

    /// Never fabricates values: without Spatial Mixer returns an unavailable
    /// report with zero samples. Invalid/PHASE items in a batch go to `errors`
    /// and never contaminate `samples`.
    public static func scan(_ requests: [SpatialBasisRequest],
                            baseSettings: SpatialSettings = SpatialSettings()) -> SpatialBasisScanReport {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let build = currentOSBuild
        guard AppleCapabilities.spatialMixer else {
            return SpatialBasisScanReport(
                spatialMixerAvailable: false,
                unavailableReason: "系统未提供 Spatial Mixer，跳过 Apple HRTF 黑盒空间基测量",
                osVersion: osVersion, osBuild: build, samples: [], errors: []
            )
        }
        var samples: [SpatialBasisSample] = []
        var errors: [SpatialBasisFailure] = []
        for request in requests {
            autoreleasepool {
                do { samples.append(try measure(request, baseSettings: baseSettings, osBuild: build)) }
                catch { errors.append(SpatialBasisFailure(request: request, message: String(describing: error))) }
            }
        }
        return SpatialBasisScanReport(
            spatialMixerAvailable: true, unavailableReason: nil,
            osVersion: osVersion, osBuild: build, samples: samples, errors: errors
        )
    }
}
