// Native estimates first. The reference trajectories are only read after both renders.
import Foundation
@main struct R11Probe {
    static func main() throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1])
        let list = try String(contentsOf:root.appendingPathComponent("cases.txt"),encoding:.utf8)
        for line in list.split(separator:"\n") {
            let dir = root.appendingPathComponent(String(line))
            func read(_ name:String)throws->R9.PCM {
                let data = try Data(contentsOf:dir.appendingPathComponent(name))
                guard data.count%8==0 else { throw R9.Failure.invalid }
                var a = R9.PCM(repeating:.zero,count:data.count/8)
                _ = a.withUnsafeMutableBytes { data.copyBytes(to:$0) }
                return a
            }
            func save(_ name:String,_ v:R9.PCM)throws {
                try v.withUnsafeBytes { try Data($0).write(to:dir.appendingPathComponent(name)) }
            }
            let x = try read("mix")
            let start = ProcessInfo.processInfo.systemUptime
            var block:R9.Block?
            let legacy = try R9.analyze(x,rate:48000,inspect:{_,b,_ in block = b})
            let mid = ProcessInfo.processInfo.systemUptime
            var o = R9.Options(); o.anonymous = true
            let trial = try R9.analyze(x,rate:48000,options:o)
            let end = ProcessInfo.processInfo.systemUptime
            guard let b = block, trial.blocks.count==1, legacy.controls==trial.controls,
                  trial.peak<1e-6 else { throw R9.Failure.reconstruction }
            var direct = R9.PCM(repeating:.zero,count:x.count)
            for y in b.images { for i in y.indices {direct[i] += y[i]} }
            try save("direct",b.aggregate ?? direct)
            let anonymous = trial.lanes.filter{$0.group==0}
            if !anonymous.isEmpty {
                guard anonymous.count==2,trial.controls.isEmpty,legacy.lanes.isEmpty,
                      b.tracks.uncertain,b.tracks.method=="moment" else { throw R9.Failure.placement }
                // A permutation of the two input labels cannot change either output.
                let reversed = try R9.anonymousPair(b.images[1],b.images[0],b.tracks.paths[1],b.tracks.paths[0],
                    [1,2],48000,x.count,o.send,{false})
                for j in 0..<2 {
                    guard reversed.count==2,reversed[j].audio==anonymous[j].audio,
                          reversed[j].pan==anonymous[j].pan else { throw R9.Failure.reconstruction }
                }
                var invalid = o; invalid.placements[0] = .init(azimuth:20,elevation:0)
                do { _ = try R9.render(trial,invalid); throw R9.Failure.invalid }
                catch R9.Failure.placement {}
            } else {
                guard legacy.bed==trial.bed,legacy.lanes.count==trial.lanes.count else { throw R9.Failure.invalid }
            }
            let base = R9.Scene(rate:48000,bed:x,lanes:[],peak:0,blocks:[])
            try save("stereo",R9.render(base,o))
            try save("r9",R9.render(legacy,R9.Options()))
            try save("r11",R9.render(trial,o))
            try save("bed",trial.bed)
            let info = [b.solver,String(legacy.controls.count),String(anonymous.count),String(trial.peak),
                        String(mid-start),String(end-mid)]
            try info.joined(separator:",").write(to:dir.appendingPathComponent("info"),atomically:true,encoding:.utf8)
            let mono = try read("mono"), path = try read("pan"), background = try read("ambient")
            var ref = R9.Scene(rate:48000,bed:background,lanes:[],peak:0,blocks:[])
            for j in 0..<2 {
                ref.lanes.append(R9.Lane(id:j+1,group:j+1,part:"oracle",pan:path.map{Double($0[j])},audio:mono.map{$0[j]}))
            }
            try save("reference",R9.render(ref,o))
        }
        print("R11CHECK rendered all four conditions")
    }
}
