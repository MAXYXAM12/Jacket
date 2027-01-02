import Foundation

extension R9 {
    /// Standalone 48 kHz kernel, with externally supplied directions as in live9.py.
    /// Push three zero blocks at EOF. Drop the initial 768 samples from each lane.
    final class Live {
        let delay = 768, count:Int, fft:FFT
        private var state:Online, age = 0, noise = 1e-12
        private var history = PCM(repeating:.zero,count:1024)
        private var output:[PCM], cov = [H](), power = [Double]()
        private let window = hann(1024).map{sqrt($0)}
        init(count:Int)throws {
            guard (1...5).contains(count) else { throw Failure.invalid }
            self.count = count
            state = Online(513,count,0.94)
            output = .init(repeating:PCM(repeating:.zero,count:1024),count:count+1)
            fft = try FFT(1024)
        }
        func push(_ x:PCM,pan:[Double])throws->[PCM] {
            guard x.count==256,x.allSatisfy({$0.x.isFinite && $0.y.isFinite}),pan.count==count,
                  pan.allSatisfy({abs($0)<=1}) else { throw Failure.invalid }
            history.removeFirst(256); history += x
            let z = fft.forward(history,0,window)
            if cov.isEmpty { cov = z.map{$0.cov} }
            else { for i in z.indices { cov[i] = cov[i]*0.78+z[i].cov*0.22 } }
            if age%4==0 {
                let levels = cov.map{$0.x+$0.y}
                noise = max(1e-12,0.0002*levels.reduce(0,+)/513,0.55*quant(levels,0.1))
                power = state.step(cov[...],pan,noise)
            }
            age += 1
            let d = pan.map(proj)
            var images = Array(repeating:z,count:count+1)
            for i in z.indices {
                var m = H(noise,noise,0,0)
                for j in 0..<count { m += d[j]*power[i*count+j] }
                let u = apply(inv(m),z[i])
                var residual = z[i]
                for j in 0..<count {
                    let v = apply(d[j]*power[i*count+j],u)
                    images[j][i] = v
                    residual.l -= v.l; residual.r -= v.r
                }
                images[count][i] = residual
            }
            let synth = window.map{$0*0.5}
            var result = [PCM]()
            for j in output.indices {
                fft.add(images[j],0,synth,&output[j])
                result.append(Array(output[j].prefix(256)))
                output[j].removeFirst(256)
                output[j] += PCM(repeating:.zero,count:256)
            }
            return result
        }
    }
}
