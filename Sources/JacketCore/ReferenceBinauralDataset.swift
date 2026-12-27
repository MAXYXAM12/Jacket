import Foundation

/// Session-only data for the offline renderer. A measured BRIR contains the
/// room and both ears, so it is exclusive with synthetic room/HRTF stages.
public enum ReferenceBinauralDataset: Sendable {
    case hrir(SOFAHRIRReference)
    case brir(StereoBRIR)

    public struct StereoBRIR: Decodable, Sendable {
        let format: String
        let sampleRate: Double
        let license: String
        // One measured pair per front signal: left speaker then right speaker.
        let leftSpeakerToLeft, leftSpeakerToRight, rightSpeakerToLeft, rightSpeakerToRight: [Double]

        func checked() throws -> Self {
            guard format == "jacket-stereo-brir-1", sampleRate.isFinite,
                  (8_000...192_000).contains(sampleRate), !license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  license.utf8.count <= 8192 else { throw SOFAHRIRReference.Invalid.metadata }
            let kernels = [leftSpeakerToLeft, leftSpeakerToRight, rightSpeakerToLeft, rightSpeakerToRight]
            // Cap total convolution cost for the first offline lab.
            let cap = min(32_768, Int(sampleRate * 2))
            guard leftSpeakerToLeft.count == leftSpeakerToRight.count,
                  rightSpeakerToLeft.count == rightSpeakerToRight.count, kernels.allSatisfy({ (1...cap).contains($0.count)
                && $0.allSatisfy({ $0.isFinite && abs($0) <= 8 }) }),
                kernels.contains(where: { $0.contains(where: { abs($0) >= 1e-12 }) })
            else { throw SOFAHRIRReference.Invalid.samples }
            return self
        }
    }

    public struct HeadphoneProfile: Decodable, Sendable {
        private let format: String
        public let sampleRate: Double
        public let referencePlane: String
        private let left, right, target: [Double]

        var pair: HeadphoneCompensationReference.Pair {
            get throws {
                guard format == "jacket-hptf-1", sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
                      !referencePlane.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      referencePlane.utf8.count <= 1024 else { throw SOFAHRIRReference.Invalid.metadata }
                return try HeadphoneCompensationReference.design(left:left,right:right,target:target)
            }
        }
        public static func read(_ data: Data) throws -> Self {
            guard data.count <= 512 * 1024 else { throw SOFAHRIRReference.Invalid.dimensions }
            let profile = try JSONDecoder().decode(Self.self,from:data)
            _ = try profile.pair
            return profile
        }
    }

    public var sampleRate: Double {
        switch self {
        case .hrir(let d): return d.sampleRate
        case .brir(let d): return d.sampleRate
        }
    }

    public static func read(_ data: Data) throws -> Self {
        struct Header: Decodable { let format: String }
        guard data.count <= 64 * 1024 * 1024 else { throw SOFAHRIRReference.Invalid.dimensions }
        let decoder = JSONDecoder()
        switch try decoder.decode(Header.self, from:data).format {
        case "jacket-stereo-brir-1": return .brir(try decoder.decode(StereoBRIR.self, from:data).checked())
        case "jacket-decoded-sofa-1": return .hrir(try DecodedSOFAHRIR.read(data))
        default: throw SOFAHRIRReference.Invalid.metadata
        }
    }

    func kernels(left: SIMD3<Double>, right: SIMD3<Double>,
                 compensation: HeadphoneProfile?) throws -> ([Double], [Double], [Double], [Double]) {
        let a, b: BinauralRoomKernelReference.Source
        switch self {
        case .hrir(let data):
            guard let l = try data.response(direction: left).makeDirectionalHRIR(direction: left),
                  let r = try data.response(direction: right).makeDirectionalHRIR(direction: right),
                  l.left.count <= 8192, r.left.count <= 8192 else { throw SOFAHRIRReference.Invalid.samples }
            a = .dryHRIR(.init(left:l.left,right:l.right,sampleRate:sampleRate))
            b = .dryHRIR(.init(left:r.left,right:r.right,sampleRate:sampleRate))
        case .brir(let data):
            // Direction is fixed by the measured speaker/ear relationships.
            a = .measuredBRIR(.init(left:data.leftSpeakerToLeft,right:data.leftSpeakerToRight,sampleRate:sampleRate))
            b = .measuredBRIR(.init(left:data.rightSpeakerToLeft,right:data.rightSpeakerToRight,sampleRate:sampleRate))
        }
        let correction = try compensation?.pair
        let l = try BinauralRoomKernelReference.prepare(a,compensation:correction,compensationSampleRate:compensation?.sampleRate)
        let r = try BinauralRoomKernelReference.prepare(b,compensation:correction,compensationSampleRate:compensation?.sampleRate)
        return (l.impulse.left,l.impulse.right,r.impulse.left,r.impulse.right)
    }
}
