import Foundation
@main enum ReferenceBinauralChecks {
    static func main() throws {
        let data = Data("""
        {"format":"jacket-stereo-brir-1","license":"synthetic test","sampleRate":48000,
         "leftSpeakerToLeft":[1,0,0],"leftSpeakerToRight":[0,0.2,0],
         "rightSpeakerToLeft":[0,0,0.3],"rightSpeakerToRight":[0.8,0,0]}
        """.utf8)
        let d = try ReferenceBinauralDataset.read(data)
        guard case .brir = d else { preconditionFailure("room provenance") }
        let v = SIMD3<Double>(0,0,-1)
        let f = try OfflineHRIRRenderer(reference:d,left:v,right:v,blockSize:8)
        var basic = f
        var inL = [Double](repeating:0,count:8), inR = inL
        inL[0] = 1; inR[0] = 0.5
        var out = Array(repeating:[Double](repeating:0,count:8),count:4)
        precondition(basic.process(left:inL,right:inR,outputs:&out))
        precondition(abs(out[0][0]-1) < 1e-12 && abs(out[1][1]-0.2) < 1e-12)
        precondition(abs(out[2][2]-0.15) < 1e-12 && abs(out[3][0]-0.4) < 1e-12)
        func profile(rate: Double, plane: String) throws -> ReferenceBinauralDataset.HeadphoneProfile {
            let values = [Double](repeating:1,count:65)
            let p: [String:Any] = [
                "format":"jacket-hptf-1","referencePlane":plane,"sampleRate":rate,
                "left":values,"right":values,"target":values
            ]
            return try .read(JSONSerialization.data(withJSONObject:p))
        }
        let hp = try profile(rate:48000,plane:"synthetic")
        var corrected = try OfflineHRIRRenderer(reference:d,left:v,right:v,headphone:hp,blockSize:8)
        // Flat identical measured and target curves reproduce the original
        // impulse with 32 frames of common linear-phase delay.
        for t in 0...4 {
            precondition(corrected.process(left:t == 0 ? inL : inL.map { _ in 0 },
                                           right:t == 0 ? inR : inR.map { _ in 0 },outputs:&out))
            if t < 4 { precondition(out.flatMap { $0 }.allSatisfy { abs($0) < 1e-10 }) }
        }
        precondition(abs(out[0][0]-1) < 1e-10 && abs(out[2][2]-0.15) < 1e-10)
        do {
            _ = try OfflineHRIRRenderer(reference:d,left:v,right:v,headphone:profile(rate:44100,plane:"synthetic"))
            preconditionFailure("accepted wrong-rate HpTF")
        } catch BinauralRoomKernelReference.Invalid.sampleRate {}
        let broken = String(decoding:data,as:UTF8.self).replacingOccurrences(of:"[0,0.2,0]",with:"[0,0.2]")
        do { _ = try ReferenceBinauralDataset.read(Data(broken.utf8)); preconditionFailure("unequal ear length accepted") }
        catch SOFAHRIRReference.Invalid.samples {}
        print("BRIR parser, four ear paths, HpTF delay, wrong rate and invalid shape passed")
    }
}
