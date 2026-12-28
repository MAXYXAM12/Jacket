// swiftc -O Scripts/BenchmarkNMF.swift -o /tmp/JacketBench && /tmp/JacketBench
// Isolated three-pass rank-four IS update. Excludes initialization, STFT,
// EM and WPE. GPU time includes upload, submission, synchronization and readback.
import Foundation
import Metal

let source = """
#include <metal_stdlib>
using namespace metal;
kernel void update(device const float *v [[buffer(0)]],
                   device float4 *w [[buffer(1)]], device float4 *h [[buffer(2)]],
                   constant uint3 &dims [[buffer(3)]], uint i [[thread_position_in_grid]]) {
    uint f=dims.x, t=dims.y, axis=dims.z;
    float4 a=0,b=0;
    for(uint j=0;j<(axis?t:f);++j) {
        uint m=axis?j:i,k=axis?i:j;
        float g=1e-17f+dot(w[k],h[m]);
        float4 d=(axis?h[m]:w[k])/g;
        a+=d*(v[m*f+k]/g); b+=d;
    }
    float4 factor=sqrt((a+1e-17f)/(b+1e-17f));
    if(axis) w[i]*=factor; else h[i]*=factor;
}
"""
typealias Row = SIMD4<Double>
func run(_ f:Int, _ t:Int) throws {
    let v = (0..<(f*t)).map { 0.001 + abs(sin(Double($0)*0.0017)) }
    let w = (0..<f).map { Row(repeating:0.05+Double($0%7)*0.01) }
    let h = (0..<t).map { i -> Row in
        var x = Row(repeating:0.15); x[i*4/t]=1; return x
    }
    func cpu() -> [Row] {
        var a=w,b=h
        for _ in 0..<3 {
            for axis in [false,true] {
                for i in 0..<(axis ? f:t) {
                    var up = Row.zero, down = Row.zero
                    for j in 0..<(axis ? t:f) {
                        let m=axis ? j:i, k=axis ? i:j
                        let g=1e-17+(a[k]*b[m]).sum()
                        let d=(axis ? b[m]:a[k])/g
                        up += d * (v[m*f+k]/g)
                        down += d
                    }
                    let gain=((up+1e-17)/(down+1e-17)).squareRoot()
                    if axis { a[i] *= gain } else { b[i] *= gain }
                }
            }
        }
        return a+b
    }
    func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    let ref=cpu()
    var times=[Double]()
    for _ in 0..<5 {
        let start=clock(), x=cpu()
        times.append(clock()-start)
        precondition(x == ref)
    }
    print(f,t,"Float64 CPU median ms",times.sorted()[2])
    guard let device=MTLCreateSystemDefaultDevice(),let queue=device.makeCommandQueue() else {
        print("SKIP Metal unavailable"); return
    }
    let kernel=try device.makeLibrary(source:source,options:nil).makeFunction(name:"update")!
    let pipeline=try device.makeComputePipelineState(function:kernel)
    func gpu() throws -> [Row] {
        let x=v.map(Float.init), y=w.map { SIMD4<Float>($0) }, z=h.map { SIMD4<Float>($0) }
        let buffers=[device.makeBuffer(bytes:x,length:x.count*4,options:.storageModeShared)!,
                     device.makeBuffer(bytes:y,length:f*16,options:.storageModeShared)!,
                     device.makeBuffer(bytes:z,length:t*16,options:.storageModeShared)!]
        let job=queue.makeCommandBuffer()!
        for _ in 0..<3 {
            for axis in 0...1 {
                let encoder=job.makeComputeCommandEncoder()!
                encoder.setComputePipelineState(pipeline)
                for (i,b) in buffers.enumerated() { encoder.setBuffer(b,offset:0,index:i) }
                var dims=SIMD3<UInt32>(UInt32(f),UInt32(t),UInt32(axis))
                encoder.setBytes(&dims,length:16,index:3)
                encoder.dispatchThreads(MTLSize(width:axis == 1 ? f:t,height:1,depth:1),
                    threadsPerThreadgroup:MTLSize(width:pipeline.threadExecutionWidth,height:1,depth:1))
                encoder.endEncoding()
            }
        }
        job.commit(); job.waitUntilCompleted()
        if let error=job.error { throw error }
        var out=[Row]()
        for i in 1...2 {
            let p=buffers[i].contents().assumingMemoryBound(to:SIMD4<Float>.self)
            for j in 0..<(i==1 ? f:t) { out.append(Row(p[j])) }
        }
        return out
    }
    _ = try gpu()
    times.removeAll()
    var worst=0.0
    for _ in 0..<5 {
        let start=clock(), x=try gpu()
        times.append(clock()-start)
        for (a,b) in zip(ref,x) {
            for j in 0..<4 { precondition(b[j].isFinite); worst=max(worst,abs(a[j]-b[j])/max(1e-10,abs(a[j]))) }
        }
    }
    print(device.name,"Float32 median ms",times.sorted()[2],"max relative error",worst)
}
try run(1025,384)
try run(2049,384)
