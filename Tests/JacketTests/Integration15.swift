import Foundation
import AVFoundation
import JacketCore

func checkIntegration15() throws {
    let legacy = Data(#"{"hfSoftenEnabled":false,"hfSoftenDb":-5}"#.utf8)
    let migrated = try JSONDecoder().decode(SpatialSettings.self,from:legacy)
    try expect(migrated.sideHighGainDb == 0,"disabled HF shelf legacy migration")
    func preset(_ name: String) throws -> SpatialSettings {
        let folder = name.hasPrefix("M") ? "014" : name.hasPrefix("N") ? "015b" : "015"
        let url = URL(fileURLWithPath:"Experiments/\(folder)/Presets/\(name).json")
        return try ListeningPreset.imported(Data(contentsOf:url),existing:[]).spatial
    }
    let source = try makeTestFile(rate:48_000,seconds:5.138)
    defer { try? FileManager.default.removeItem(at:source) }
    for name in ["M0","M5"] {
        let settings = try preset(name)
        func prepare(_ tail: Double) throws -> PreparedAudio {
            try AudioPipeline.prepare(url:source,targetSampleRate:48_000,peakProtection:true,ceilingDb:-1,
                                      spatial:SpatialPrepConfig(settings:settings),spatialExportTailSeconds:tail)
        }
        let dry = try prepare(0), wet = try prepare(2)
        let a = try require(dry.spatial,"program"), b = try require(wet.spatial,"padded")
        try expect(dry.spatialHeadroomGain == wet.spatialHeadroomGain,"headroom invariant")
        let n = Int(dry.buffer.frameLength)
        func planes(_ v: SpatialChannels) -> [AVAudioPCMBuffer] {
            v.buffers + v.routed + [v.stereoBuffer,v.lateBed].compactMap { $0 }
        }
        try expect(planes(a).count == planes(b).count,"same topology")
        for (x,y) in zip(planes(a),planes(b)) {
            try expect(Int(y.frameLength) == n+96000 && x.format == y.format,"tail extent")
            for channel in 0..<Int(x.format.channelCount) {
                let l = try require(x.floatChannelData?[channel],"reference")
                let r = try require(y.floatChannelData?[channel],"padded")
                try expect(memcmp(l,r,n*4) == 0,"tail must not change program PCM")
            }
        }
        let late = try require(b.lateBed?.floatChannelData?[0],"late bus")
        try expect((n..<(n+96000)).contains(where: { abs(late[$0]) > 1e-10 }),"late field drains")
        print("PASS",name,"program PCM identical, static gain unchanged, non-empty late field")
    }
    for name in (0...7).map({ "M\($0)" }) + ["N6","N7"] + (1...6).map({"J15-\($0)"}) {
        let s = try preset(name)
        let c = SpatialPrepConfig(settings:s)
        try expect(!(c.covarianceStrength > 0 && c.directionalSendCovariance > 0),"single covariance stage")
        if name == "J15-4" {
            try expect(c.confidenceProtection && c.directionalSendCovariance > 0 && c.lateSendBudgetEnabled,"experiment switches")
            let report = try SpatialAudit.run(s)
            let names = report.planes.map(\.plane)
            try expect(names.contains(where: { $0.hasPrefix("primaryAfterEM") }) &&
                       names.contains(where: { $0.hasPrefix("primaryAfterWPE") }),"independent snapshots")
            try expect(report.foldError < 1e-6 && report.residualRetention.allSatisfy { ($0 ?? -1) >= 0 && ($0 ?? 2) <= 1 },"fold and confidence bounds")
            _ = try JSONEncoder().encode(report)
            print("PASS diagnostic planes",names,"fold",report.foldError,"band retention",report.residualRetention)
        }
    }
    print("PASS 16 presets including 8 fixed combinations and 6 independent comparisons")
}
