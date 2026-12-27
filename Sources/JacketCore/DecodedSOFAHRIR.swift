import Foundation

/// Decoder for the offline NetCDF bridge, not an in-renderer container loader.
public enum DecodedSOFAHRIR {
    private struct Payload: Decodable {
        let format, convention, dataType, coordinates, samplingRateUnits: String
        let license: String?
        let sourcePositions, receiverPositions, delaySamples: [[Double]]
        let listenerPosition, listenerView, listenerUp, samplingRates: [Double]
        let ir: [[[Double]]]
    }

    public static func read(_ data: Data) throws -> SOFAHRIRReference {
        guard data.count <= 64 * 1024 * 1024 else { throw SOFAHRIRReference.Invalid.dimensions }
        let p = try JSONDecoder().decode(Payload.self, from: data)
        guard p.format == "jacket-decoded-sofa-1" else { throw SOFAHRIRReference.Invalid.metadata }
        let coordinates: SOFAHRIRReference.Coordinates
        switch p.coordinates {
        case "sphericalDegreesMetres": coordinates = .sphericalDegreesMetres
        case "cartesianMetres": coordinates = .cartesianMetres
        default: throw SOFAHRIRReference.Invalid.metadata
        }
        func vector(_ a: [Double]) throws -> SIMD3<Double> {
            guard a.count == 3 else { throw SOFAHRIRReference.Invalid.dimensions }
            return SIMD3(a[0], a[1], a[2])
        }
        return try SOFAHRIRReference(convention: p.convention, dataType: p.dataType, license: p.license,
            coordinates: coordinates, sourcePositions: p.sourcePositions.map(vector),
            listenerPosition: vector(p.listenerPosition), listenerView: vector(p.listenerView),
            listenerUp: vector(p.listenerUp), receiverPositions: p.receiverPositions.map(vector),
            samplingRates: p.samplingRates, samplingRateUnits: p.samplingRateUnits, ir: p.ir,
            delaySamples: p.delaySamples)
    }
}
