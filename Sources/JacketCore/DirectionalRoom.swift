import Foundation
import AVFAudio
import simd

/// Pressure gains at the nominal listener, before headphone rendering.
/// Distance loss is accounted for once. Direct and reflected nodes are on
/// the same listener-centred sphere, including when elevation is nonzero.
public enum DirectionalRoom {
    public static func paths(_ s:SpatialSettings, side:Int) -> [ImageSourceRoom.Reflection] {
        guard (0...4).contains(side), side <= 2 || s.usesFiveDirections else { return [] }
        let scale = s.erPreset.roomScale
        let r = s.speakerRadiusMeters * s.sideDistanceFactor
        let theta = side == 2 ? 0 : s.sideAzimuthDeg * .pi / (side >= 3 ? 360 : 180)
        let p = SIMD3<Double>((side == 0 || side == 3 ? -1 : 1)*r*sin(theta),s.sideElevationMeters,-r*cos(theta))
        let direct = simd_length(p)
        let half = SIMD3<Double>(max(2.4*scale,r+0.65),max(1.5,1.5*scale),max(3.2*scale,r+0.65))
        // Surface pressure coefficient, low/high shelf offsets in dB.
        let material: [(Double,Double,Double)] = [
            (0.65,0.4,-3.2),(0.65,0.4,-3.2),(0.40,-1,-7),
            (0.48,0,-5),(0.55,0.5,-4),(0.52,0,-5.5)]
        var paths = [[0],[1],[2],[3],[4],[5]]
        if s.next.extraReflections { paths += [[0,5],[1,5]] }
        var result = [ImageSourceRoom.Reflection]()
        for walls in paths {
            var image = p
            var coefficient = 1.0, lo = 0.0, hi = 0.0
            var labels = [String]()
            for wall in walls {
                let axis = wall/2
                image[axis] = (wall%2 == 0 ? -2 : 2)*half[axis] - image[axis]
                let m = material[wall]
                coefficient *= m.0; lo += m.1; hi += m.2
                if wall < 2 && side < 2 { labels.append(wall == side ? "同侧" : "对侧") }
                else { labels.append(["左墙","右墙","地面","顶面","前墙","后墙"][wall]) }
            }
            let length = simd_length(image)
            guard length > direct, direct > 0 else { continue }
            let direction = image/length
            var emission = -direction
            for wall in walls { emission[wall/2] *= -1 }
            let cosine = max(-1.0,min(1.0,simd_dot(emission,-p/direct)))
            let pattern = 0.76 + 0.24*cosine
            var delay = (length-direct)/343.0
            // Optional deterministic timing diversity. No level randomisation.
            // Mirror pairs use the same offsets with opposite signs. A centre
            // source always retains equal arrival times for both lateral rays.
            if s.next.staggeredReflections && side != 2 && walls[0] < 2 {
                let sign = walls[0] == 0 ? -1.0 : 1.0
                delay += sign * min(delay*0.08, walls.count == 1 ? 0.00023 : 0.00037)
            }
            var path = ImageSourceRoom.Reflection(direction:direction,lengthMeters:length,
                relativeDelaySeconds:delay,gain:coefficient*direct/length*pattern)
            path.surface = labels.joined(separator:" · ")
            path.order = walls.count
            path.lowShelfDB = lo+1.4*(1-cosine)
            path.highShelfDB = hi-3.5*(1-cosine)
            result.append(path)
        }
        return result
    }

    /// Midband, incoherent path estimate at the sends, before HRTF and
    /// feedback. Keep the stronger source within a -9 dB wet power budget.
    public static func wetTrimDB(_ s:SpatialSettings) -> Double {
        guard s.usesCalibratedRoom, s.next.jointRoomBudget else { return 0 }
        let er = s.sideReverbBlend * pow(10,s.earlyLevelDb/20)
        let lr = s.next.lateEnabled ? pow(10,s.lateLevelDb/20) : 0
        let count = s.usesFiveDirections ? 5 : s.usesIndependentCenter ? 3 : 2
        let worst = (0..<count).map { side in
            paths(s,side:side).reduce(0.0) { $0 + $1.gain * $1.gain }
        }.max() ?? 0
        return min(0,-9 - 10*log10(max(1e-15,worst*er*er+lr*lr)))
    }
    public static func earlySend(_ s:SpatialSettings) -> Double {
        s.sideReverbBlend * pow(10,(s.earlyLevelDb + wetTrimDB(s))/20)
    }
    public static func directRadius(_ s:SpatialSettings) -> Double {
        hypot(s.speakerRadiusMeters*s.sideDistanceFactor,s.sideElevationMeters)
    }
    static func makeEQ(_ path:ImageSourceRoom.Reflection,rate:Double) -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands:2)
        for (i,band) in eq.bands.enumerated() {
            band.filterType = i == 0 ? .lowShelf : .highShelf
            band.frequency = Float(i == 0 ? 320 : min(3600,rate*0.4))
            band.gain = Float(i == 0 ? path.lowShelfDB : path.highShelfDB)
            band.bypass = false
        }
        return eq
    }
}

extension SpatialChannels {
    static func tailFormat(_ format:AVAudioFormat,fdn:Bool) -> AVAudioFormat? {
        var fmt=format
        if fdn {
            guard let layout=AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_DiscreteInOrder | 8)
            else { return nil }
            fmt=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:format.sampleRate,
                              interleaved:false,channelLayout:layout)
        }
        return fmt
    }
    static func makeTail(_ format:AVAudioFormat,_ frames:AVAudioFrameCount,fdn:Bool = false, diskBacked:Bool = false) -> AVAudioPCMBuffer? {
        guard let fmt = tailFormat(format,fdn:fdn) else { return nil }
        guard let buffer = PreparedPCMAllocator.make(fmt,frames:frames,diskBacked:diskBacked) else { return nil }
        buffer.frameLength = frames
        return buffer
    }
}

public extension DirectionalRoom {
    struct Reference: Sendable {
        public let earlyRatioDB: Double?
        public let drrDB: Double?
        public let c80DB: Double?
        public let edt: Double?
        public let earliestReflectionMilliseconds: Double?
        public let directEnergyFraction: Double
        public let earlyEnergyFraction: Double
        public let lateEnergyFraction: Double
    }
    // Reference plane: impulse energy by independent path, flat mid-band
    // coefficients and inverse direct distance. No inter-path phase or HRTF.
    static func reference(_ settings: SpatialSettings, side: Int) -> Reference? {
        var s = settings
        s.normalize()
        guard s.usesCalibratedRoom, (0...2).contains(side) else { return nil }
        let rate = 48000.0
        let distance = max(s.distanceReferenceMeters,directRadius(s))
        let dry = s.distanceReferenceMeters / (s.distanceReferenceMeters +
            s.distanceRolloffFactor * (distance-s.distanceReferenceMeters))
        let config = SpatialPrepConfig(settings:s)
        let seconds = max(0.5, 2*config.lateRt60Seconds*config.roomPreset.roomScale+0.2)
        var energy = [Double](repeating:0,count:Int(rate*seconds))
        let direct = dry*dry
        var early = 0.0
        var earliest: Double?
        for p in paths(s,side:side) {
            let index = Int((p.relativeDelaySeconds*rate).rounded())
            guard energy.indices.contains(index) else { return nil }
            let gain = dry * earlySend(s) * p.gain
            if gain > 0 { earliest = min(earliest ?? .infinity, p.relativeDelaySeconds * 1000) }
            energy[index] += gain*gain
            early += gain*gain
        }
        if config.fdnEnabled {
            let network=DiffuseFDN.Multiband(rate:rate,config:config)
            for i in energy.indices {
                if i%4096==0 && Task.isCancelled { return nil }
                let x = i == 0 ? (side==2 ? sqrt(0.5):1.0) : 0
                let wet=network.sample(side==1 ? 0:x,side==0 ? 0:x)
                energy[i]+=(wet*wet).sum()
            }
        } else if config.separateTail {
            var a = SpatialRoomProcessor.State(sampleRate:rate,config:config,send:1)
            var b = SpatialRoomProcessor.State(sampleRate:rate,config:config,send:1,channelVariant:1)
            for i in energy.indices {
                if i%4096 == 0 && Task.isCancelled { return nil }
                let l = a.lateSample(i == 0 ? 1 : 0)
                let r = b.lateSample(i == 0 ? 1 : 0)
                energy[i] += side == 0 ? l*l : (side == 1 ? r*r : 0.5*(l*l+r*r))
            }
        }
        func ratio(_ a:Double,_ b:Double) -> Double? { a > 0 && b > 0 ? 10*log10(a/b) : nil }
        let wet = energy.reduce(0,+)
        energy[0] += direct
        let limit = Int(0.08*rate)
        let c80 = ratio(energy.prefix(limit).reduce(0,+),energy.dropFirst(limit).reduce(0,+))
        let total = direct + wet
        guard total.isFinite, total > 0 else { return nil }
        return Reference(earlyRatioDB:ratio(direct,early),drrDB:ratio(direct,wet),c80DB:c80,
                         edt:earlyDecay(energy,rate:rate), earliestReflectionMilliseconds: earliest,
                         directEnergyFraction: direct / total, earlyEnergyFraction: early / total,
                         lateEnergyFraction: max(0, wet - early) / total)
    }
    static func earlyDecay(_ energy: [Double], rate: Double) -> Double? {
        RoomDecayMeasurement.earlyDecay(energy, sampleRate: rate)
    }
}
