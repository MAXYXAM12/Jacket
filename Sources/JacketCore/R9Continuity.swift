import Foundation

extension R9 {
    /// Owned by one file preparation. Only the final block's overlap and
    /// rendered center trajectories survive a scene boundary.
    final class Continuity {
        private var previous:Link?
        private var centers = [Int:[Double]]()
        private var nextID = 1
        private(set) var carried = 0
        private(set) var boundaries = 0

        func candidates(_ first:Block)->[Int] {
            previous?.match(first) ?? []
        }

        // Match only independent controls. Even one rejected partner prevents
        // an old group from silently turning into an editable individual.
        func join(_ scene:inout Scene, _ incoming:[Int], _ last:Link?,
                  _ localGroups:[Int:Int]) {
            if previous != nil { boundaries += 1 }
            let uses = Dictionary(grouping:Array(localGroups.keys),by:{localGroups[$0] ?? 0})
            let named = scene.lanes.filter{$0.part=="C" && $0.group>0}
            var remap = [Int:Int]()
            var shifts = [Int:[Double]]()
            let steps = overlap/step
            for lane in named where uses[lane.group]?.count==1 && lane.id==lane.group {
                // First-block IDs are allocated consecutively from 1.
                guard incoming.indices.contains(lane.id-1),lane.pan.count>=steps else {continue}
                let old = incoming[lane.id-1]
                guard old>0,let prior = centers[old],prior.count==steps else {continue}
                let difference = (0..<steps).map{prior[$0]-lane.pan[$0]}
                guard quant(difference.map{abs($0)},0.9)<0.14 else {continue}
                remap[lane.id] = old
                var shift = [Double](repeating:0,count:steps)
                for t in shift.indices {
                    let fade = cos(rad*Double(t)/Double(steps))
                    shift[t] = clip(difference[t],-0.10,0.10)*fade*fade
                }
                shifts[lane.id] = shift
                carried += 1
            }
            // Reserve unique numbers even for a group leader whose own
            // channel fell below the energy threshold.
            for id in localGroups.keys.sorted() where remap[id]==nil {
                remap[id] = nextID; nextID += 1
            }
            var nextCenters = [Int:[Double]]()
            let ending = Set(last?.ids ?? [])
            for i in scene.lanes.indices {
                let local = scene.lanes[i].id, group = scene.lanes[i].group
                if let shift = shifts[local] {
                    let oldPan = scene.lanes[i].pan
                    var pan = oldPan
                    for t in shift.indices {pan[t] = clip(oldPan[t]+shift[t],-1,1)}
                    // Reconcile the changed direction with the original bed.
                    // The signal itself keeps the identical time base and gain.
                    let end = min(scene.bed.count,overlap*scene.rate/48000)
                    for j in 0..<end {
                        let t = Double(j)*48000/Double(scene.rate*step)
                        let delta = gain(at(oldPan,t))-gain(at(pan,t))
                        let level = scene.lanes[i].audio[j]
                        scene.bed[j] += SIMD2<Float>(delta)*level
                    }
                    scene.lanes[i].pan = pan
                }
                guard let id = remap[local] else {continue}
                if ending.contains(local),scene.lanes[i].part=="C",local==group,
                   uses[group]?.count==1 {
                    nextCenters[id] = Array(scene.lanes[i].pan.suffix(steps))
                }
                scene.lanes[i].id = id
                scene.lanes[i].group = remap[group] ?? 0
            }
            previous = last
            if let last {
                previous?.ids = last.ids.map{remap[$0] ?? 0}
            }
            centers = nextCenters
        }
    }
}
