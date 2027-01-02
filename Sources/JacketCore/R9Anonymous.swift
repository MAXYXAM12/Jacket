import Foundation

extension R9 {
    // R11. Estimate an unordered stereo pair when direction is supported
    // but the assignment before and after a collision is not. Group 0 is
    // deliberately non-addressable. Never link these IDs across windows.
    static func anonymousPair(_ a:PCM,_ b:PCM,_ p:[Double],_ q:[Double],
                              _ ids:[Int],_ rate:Int,_ count:Int,_ send:Double,
                              _ cancel:()->Bool)throws->[Lane] {
        guard a.count==b.count, p.count==q.count,ids.count==2,send>0 else { return [] }
        let good = p.indices.filter{p[$0].isFinite && q[$0].isFinite}
        guard good.count>=37 else {return []}
        let lo = fill(zip(p,q).map{min($0,$1)})
        let hi = fill(zip(p,q).map{max($0,$1)})
        // Do not infer two directions from a sustained nearly coincident pair.
        let gaps = good.map{hi[$0]-lo[$0]}
        guard quant(gaps)>=0.30,quant(gaps,0.1)<0.45 else { return [] }
        let direct = zip(a,b).map{$0+$1}
        let band = try filterBand(direct,cancel)
        var out = PCM(repeating:.zero,count:a.count)
        var signal = 0.0, projected = 0.0
        for i in band.indices {
            if i%8192==0 && cancel() { throw Failure.cancelled }
            let t = Double(i)/Double(step)
            let left = at(lo,t), right = at(hi,t)
            let axis = gain((left+right)*0.5)
            let theta = (right-left)*Double.pi/8
            let v = V(band[i]), m = (axis*v).sum(), s = axis.x*v.y-axis.y*v.x
            // Ridge inverse of the antisymmetric component. Its gain tends
            // to zero as the images coincide, leaving side information on bed.
            let k = sin(theta)
            let sum = m/cos(theta), diff = s*k/(k*k+0.01)
            let pair = V(sum-diff,sum+diff)*0.5
            signal += norm(v); projected += norm(pair)
            out[i] = SIMD2<Float>(pair*send)
        }
        guard signal>1e-16, projected.isFinite, projected<=1.6*signal else { return [] }
        out = convert(out,48000,rate,count)
        return [Lane(id:ids[0],group:0,part:"lowPan",pan:lo,audio:out.map{$0.x}),
                Lane(id:ids[1],group:0,part:"highPan",pan:hi,audio:out.map{$0.y})]
    }
}
