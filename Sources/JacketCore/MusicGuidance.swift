import Foundation
import AVFoundation
import JacketResearch

/// A sorted timeline contains only activity information. No stems or identity
/// data leave the local track preparation task.
public struct MusicGuidance: Codable, Equatable, Sendable {
    public struct Sample: Codable, Equatable, Sendable {
        let seconds: Double
        let level: Float
        public init(_ seconds: Double, _ level: Float) {
            self.seconds = seconds
            self.level = level.isFinite ? min(1, max(0, level)) : 0
        }
    }
    public let vocal, drum, bass: [Sample]
    public let status: String
    public init(vocal: [Sample] = [], drum: [Sample] = [], bass: [Sample] = [], status: String = "") {
        func sorted(_ x: [Sample]) -> [Sample] { x.filter { $0.seconds.isFinite }.sorted { $0.seconds < $1.seconds } }
        self.vocal = sorted(vocal); self.drum = sorted(drum); self.bass = sorted(bass)
        self.status = status
    }
    struct Cursor {
        var index = 0
        mutating func value(_ timeline: [Sample], _ t: Double) -> Float {
            guard let first = timeline.first, t >= first.seconds else { return 0 }
            while index + 1 < timeline.count && timeline[index+1].seconds <= t { index += 1 }
            let a = timeline[index]
            guard index+1 < timeline.count else { return a.level * Float(max(0,1-(t-a.seconds)*2)) }
            let b = timeline[index+1]
            return a.level + (b.level-a.level)*Float((t-a.seconds)/max(1e-8,b.seconds-a.seconds))
        }
    }
}

enum ResidualRouting {
    // A bounded-memory adaptation of PA-5. Uses the existing 0.9.9 seed,
    // common STFT grid across windows, and raised-cosine overlap.
    static func refine(_ x: UnsafePointer<UnsafeMutablePointer<Float>>,
                       _ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>,
                       _ y: UnsafePointer<UnsafeMutablePointer<Float>>,
                       center: UnsafeMutablePointer<Float>?, frames: Int, rate: Double, stabilizeCenter: Bool, mode: RefinementMode, protectSustains: Bool,
                       focus: Double, transientProtection: Double, probe: ((String,Double,Range<Int>,[UnsafePointer<Float>])->Void)? = nil, commit: (Range<Int>) -> Bool = { _ in true }, continuity: Bool = false, cancelled: () -> Bool) -> Bool {
        let hop = rate > 65000 ? 1024 : 512
        let length = 384 * hop, overlap = 40 * hop
        // A window needs several complex arrays and temporary LAPACK state.
        // Cap resident scratch space, especially at high output rates.
        let lanes = DSPConcurrency.lanes(rate:rate)
        let step = length-overlap
        let windows = 1 + (max(0,frames-length)+step-1)/step
        final class Slot {
            var left: [Float]
            var right: [Float]
            var center = [Float]()
            var stages = [Float]()
            var ok = false
            init(_ n: Int) { left = .init(repeating:0,count:n); right = left }
        }
        let captureStages = probe != nil
        let slots = (0..<min(lanes, windows)).map { _ in Slot(length) }
        var first = 0
        while first < windows {
            if cancelled() { return false }
            let base = first*step, count = min(lanes,windows-first)
            withoutActuallyEscaping(cancelled) { stop in
                DispatchQueue.concurrentPerform(iterations:count) { index in
                    guard !stop() else { return }
                    let offset = base+index*step, n = min(length,frames-offset)
                    let slot = slots[index]
                    if center != nil && slot.center.count < n { slot.center = .init(repeating:0,count:n) }
                    if captureStages && slot.stages.count < n*4 { slot.stages = .init(repeating:0,count:n*4) }
                    slot.ok = slot.stages.withUnsafeMutableBufferPointer { stages in
                      slot.center.withUnsafeMutableBufferPointer { buf in
                        if continuity {
                          let prior = SpatialPriorBuilder.make(left: x[0]+offset, right: x[1]+offset,
                                                               seedLeft: l+offset, seedRight: r+offset,
                                                               frameCount: n, sampleRate: rate)
                          return prior.withUnsafeBufferPointer { pp in
                            jacketRefineWindowContinuous(x[0]+offset,x[1]+offset,l+offset,r+offset,
                              &slot.left,&slot.right,Int32(n),rate,stabilizeCenter ? 1 : 0,focus,transientProtection,
                              mode.usesNMF ? 1 : 0,mode.usesWPE ? 1 : 0,protectSustains ? 1 : 0,
                              center == nil ? nil : buf.baseAddress, pp.baseAddress) != 0
                          }
                        }
                        return jacketRefineWindowProbe(x[0]+offset,x[1]+offset,l+offset,r+offset,
                          &slot.left,&slot.right,Int32(n),rate,stabilizeCenter ? 1 : 0,focus,transientProtection,
                          mode.usesNMF ? 1 : 0,mode.usesWPE ? 1 : 0,protectSustains ? 1 : 0,
                          center == nil ? nil : buf.baseAddress,captureStages ? stages.baseAddress : nil) != 0
                      }
                    }
                }
            }
            // Preserve the serial overlap-add order. Do not publish the trailing
            // overlap until the next window has contributed to it.
            for index in 0..<count {
                let slot = slots[index]
                if !slot.ok || cancelled() { return false }
                let offset = base+index*step, n = min(length,frames-offset)
                if let probe {
                    slot.stages.withUnsafeBufferPointer { ptr in
                        guard let d = ptr.baseAddress else { return }
                        // Report analysis windows separately, before overlap-add.
                        if mode.usesNMF { probe("primaryAfterEM@"+String(offset),rate,0..<n,[d,d+n]) }
                        if mode.usesWPE { probe("primaryAfterWPE@"+String(offset),rate,0..<n,[d+2*n,d+3*n]) }
                    }
                }
                for i in 0..<n {
                    let j = i+offset
                    let w: Float = offset == 0 || i >= overlap ? 1 : Float(0.5 - 0.5*cos(.pi*Double(i)/Double(overlap)))
                    y[0][j] += w*(slot.left[i]-y[0][j])
                    y[1][j] += w*(slot.right[i]-y[1][j])
                    if let center {
                        if offset > 0 && i < overlap { center[j] += w*(slot.center[i]-center[j]) }
                        else { center[j] = slot.center[i] }
                    }
                }
            }
            first += count
            guard commit(base..<(first == windows ? frames : first*step)) else { return false }
        }
        return true
    }

    // Only touch the unpublished slice, after the original stereo room.
    // Subtracting the common dry feed here leaves the existing wet tails in LR.
    static func allocate(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>,
                         _ center: UnsafeMutablePointer<Float>?, _ span: Range<Int>,
                         _ amount: Double, _ cancelled: () -> Bool) -> Bool {
        guard let center else { return amount == 0 }
        for i in stride(from:span.lowerBound,to:span.upperBound,by:16384) {
            if cancelled() { return false }
            jacketAllocateCenter(l+i,r+i,center+i,Int32(min(16384,span.upperBound-i)),amount)
        }
        return true
    }

    struct Sender {
        var v = MusicGuidance.Cursor(), d = MusicGuidance.Cursor(), b = MusicGuidance.Cursor()
        var mGain: Float, sGain: Float
        init(_ config: SpatialPrepConfig, _ amount: Float) {
            mGain = Float(config.midSend)*amount
            sGain = Float(config.sideSend)*amount
        }
    }
    static func route(_ x: UnsafePointer<UnsafeMutablePointer<Float>>,
                      _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>,
                      _ y: UnsafePointer<UnsafeMutablePointer<Float>>, amount: Float,
                      config: SpatialPrepConfig, music: MusicGuidance, rate: Double, span: Range<Int>,
                      state: inout Sender, blendWeight: ((Double) -> Double)? = nil,
                      cancelled: () -> Bool) -> Bool {
        var mGain = state.mGain, sGain = state.sGain
        defer { state.mGain = mGain; state.sGain = sGain }
        let slew = Float(1 - exp(-1/(0.045*rate)))
        let guided = config.understand && !(music.vocal.isEmpty && music.bass.isEmpty && music.drum.isEmpty)
        if let blendWeight {
            for i in span {
                if i % 16384 == 0 && cancelled() { return false }
                let t = Double(i)/rate
                let w = Float(min(1, max(0, blendWeight(t))))
                let baseM = Float(config.midSend)*amount, baseS = Float(config.sideSend)*amount
                var targetM = baseM, targetS = baseS
                if guided {
                    let voice = state.v.value(music.vocal,t)
                    let common = 1 - 0.12*state.d.value(music.drum,t) - 0.08*state.b.value(music.bass,t)
                    targetM = baseM*common*(1-0.32*voice)
                    targetS = baseS*common*(1-0.12*voice)
                }
                targetM = baseM + w*(targetM - baseM)
                targetS = baseS + w*(targetS - baseS)
                mGain += slew*(targetM - mGain)
                sGain += slew*(targetS - sGain)
                let a = y[0][i], b = y[1][i]
                if mGain == sGain {
                    y[0][i] = a*mGain; y[1][i] = b*mGain
                } else {
                    let mid = (a+b)*0.5*mGain, side = (a-b)*0.5*sGain
                    y[0][i] = mid+side; y[1][i] = mid-side
                }
                l[i] = x[0][i]-y[0][i]; r[i] = x[1][i]-y[1][i]
            }
            return !cancelled()
        }
        for i in span {
            if i % 16384 == 0 && cancelled() { return false }
            if guided {
                let t = Double(i)/rate
                let voice = state.v.value(music.vocal,t)
                let common = 1 - 0.12*state.d.value(music.drum,t) - 0.08*state.b.value(music.bass,t)
                mGain += slew*(Float(config.midSend)*amount*common*(1-0.32*voice)-mGain)
                sGain += slew*(Float(config.sideSend)*amount*common*(1-0.12*voice)-sGain)
            }
            let a = y[0][i], b = y[1][i]
            if mGain == sGain {
                y[0][i] = a*mGain; y[1][i] = b*mGain
            } else {
                let mid = (a+b)*0.5*mGain, side = (a-b)*0.5*sGain
                y[0][i] = mid+side; y[1][i] = mid-side
            }
            l[i] = x[0][i]-y[0][i]; r[i] = x[1][i]-y[1][i]
        }
        return true
    }
}

