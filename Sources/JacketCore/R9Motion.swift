import Foundation

extension R9 {
    // R12. A source at pan p maps to the unit vector (cos(pi*p/2),
    // sin(pi*p/2)). For two independent equal-power panners the local
    // normalized moments occupy a chord. Its normal estimates the midpoint
    // even if one image becomes much louder than the other.
    struct PairMotion {
        var paths:[[Double]]
        var center:[Double]
        var confidence:[Double]
    }

    static func chordMotion(_ g:Grid,_ bands:[Int],_ moments:[SceneMoment],
                            _ q:[V],_ base:[Double],_ gap:[Double],_ k:Int)->PairMotion? {
        let n = base.count
        guard n>=37,moments.count==n,q.count==n,gap.count==n else { return nil }
        var observed = base, weight = [Double](repeating:0,count:n)
        for t in base.indices {
            // Only one sample per non-overlapping triplet of smoothed bins.
            var points = [V](), levels = [Double](), last = -3
            for f in bands where f-last>=3 {
                let h = g.c[t*bins+f]
                let e = h.x+h.y-2*g.n
                if e<6*g.n || 2*abs(h.w)>0.30*e { continue }
                var z = V(2*h.z,h.y-h.x)/e
                z /= max(1,sqrt(norm(z)))
                points.append(z); levels.append(e); last = f
            }
            guard points.count>=8 else { continue }
            let limit = 2*quant(levels)
            var mean = V.zero, mass = 0.0, sumSquares = 0.0
            for j in levels.indices {
                levels[j] = min(levels[j],limit)
                mean += points[j]*levels[j]
                mass += levels[j]; sumSquares += levels[j]*levels[j]
            }
            guard mass>epsilon else {continue}
            mean /= mass
            var xx = 0.0, yy = 0.0, xy = 0.0
            for j in points.indices {
                let z = points[j]-mean
                // Bound individual leverage on the short-interval scatter.
                let w = levels[j]/max(1,norm(z)/0.25)
                xx += w*z.x*z.x; yy += w*z.y*z.y; xy += w*z.x*z.y
            }
            let total = xx+yy
            guard total>epsilon else {continue}
            let shape = hypot(xx-yy,2*xy)/total
            var p = atan2(-2*xy,yy-xx)/(2*rad)
            if p-base[t]>1 {p -= 2}
            if p-base[t] < -1 {p += 2}
            guard abs(p)<=1,abs(p-base[t])<0.48 else {continue}
            let support = ramp((mass*mass/(sumSquares+epsilon)-6)/14)
            let confidence = support*ramp((shape-0.25)/0.55)*ramp(total/(0.018*mass))
            let apart = ramp((gap[t]-0.07)/0.22)
            weight[t] = confidence*apart
            observed[t] = p
        }
        guard weight.reduce(0,+)>Double(n)*0.08 else {return nil}
        // Iteratively reweighted local lines on both sides of the collision.
        // Anchor the intercept at the narrow frame, where direction is reliable
        // and the chord is ill-conditioned. Never fit angle to loudness alone.
        var c = base
        for pass in 0..<3 {
            var next = base
            for t in base.indices {
                var a = 0.32, b = 0.0, d = 0.5, u = a*base[t], v = 0.0
                for j in max(0,t-12)...min(n-1,t+12) {
                    let z = Double(j-t)/5
                    let local = exp(-0.5*z*z)
                    let residual = abs(observed[j]-c[j])
                    let robust = pass==0 ? 1.0 : min(1,0.055/max(1e-9,residual))
                    let w = local*weight[j]*robust
                    let anchor = local*3*ramp((0.14-moments[j].width)/0.11)
                    let y = w*observed[j]+anchor*base[j]
                    a += w+anchor; b += (w+anchor)*z; d += (w+anchor)*z*z
                    u += y; v += z*y
                }
                let fit = (u*d-b*v)/max(1e-9,a*d-b*b)
                next[t] = base[t]+clip(fit-base[t],-0.28,0.28)
            }
            c = gaussian(next,1.6,1)
        }
        // Shrink around the collision and cap per-hop changes in the correction.
        var delta = zip(c,base).map{$0-$1}
        delta[k] = 0
        for j in (k+1)..<n {delta[j] = delta[j-1]+clip(delta[j]-delta[j-1],-0.023,0.023)}
        for j in stride(from:k-1,through:0,by:-1) {delta[j] = delta[j+1]+clip(delta[j]-delta[j+1],-0.023,0.023)}
        var halfWidth = gap
        for t in base.indices {
            c[t] = clip(base[t]+delta[t],-1,1)
            let projection = q[t].x*cos(rad*c[t])+q[t].y*sin(rad*c[t])
            halfWidth[t] = acos(clip(projection,-1,1))/rad
        }
        halfWidth = gaussian(halfWidth,1.35); halfWidth[k] = gap[k]
        var low = c, high = c
        for t in base.indices {
            low[t] = clip(c[t]-halfWidth[t],-1,1)
            high[t] = clip(c[t]+halfWidth[t],-1,1)
        }
        return PairMotion(paths:[low,high],center:c,confidence:weight)
    }
}
