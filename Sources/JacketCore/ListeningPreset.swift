import Foundation

/// Portable signal processing parameters only. A file never selects a device,
/// starts capture, changes hardware volume, or requests exclusive access.
public struct ListeningPreset: Codable, Equatable, Identifiable, Sendable {
    public private(set) var id = UUID()
    private let format: String
    private let version: Int
    public var name: String
    public var spatial: SpatialSettings
    public var upsampling: Bool
    public var factor: Int
    public var converter: SRCMode
    public var filter: FilterDesignSpec
    public var filter44k: FilterDesignSpec?
    public var filter48k: FilterDesignSpec?
    public var normalization: Bool
    public var targetLUFS: Double
    public var peakProtection: Bool
    public var ceilingDB: Double

    public init(name:String, spatial:SpatialSettings, upsampling:Bool, factor:Int, converter:SRCMode,
                filter:FilterDesignSpec, normalization:Bool, targetLUFS:Double, peakProtection:Bool, ceilingDB:Double,
                filter44k: FilterDesignSpec? = nil, filter48k: FilterDesignSpec? = nil) {
        self.format="app.jacket.listening-preset"
        self.version=1
        self.name=name
        self.spatial=spatial
        self.upsampling=upsampling
        self.factor=factor
        self.converter=converter
        self.filter=filter
        self.normalization=normalization
        self.targetLUFS=targetLUFS
        self.peakProtection=peakProtection
        self.ceilingDB=ceilingDB
        self.filter44k = filter44k
        self.filter48k = filter48k
    }
    public static let fileLimit=128*1024

    /// Prepare a replacement without exposing it to storage until a verified
    /// copy of the original bytes has been written. Cancellation is not a reset.
    @_spi(Validation)
    public static func recoveredLibrary(original: Data, replacement: [Self],
                                        backup: (Data) throws -> Bool) throws -> Data? {
        let encoded = try JSONEncoder().encode(replacement.map { try $0.validated() })
        guard try backup(original) else { return nil }
        return encoded
    }
    public func validated() throws -> Self {
        var p=self
        p.name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard format=="app.jacket.listening-preset",version==1 else { throw LiveInputError("无法识别的预设格式或版本。") }
        guard (1...64).contains(p.name.count),p.name.rangeOfCharacter(from:.controlCharacters)==nil else {
            throw LiveInputError("名称应为 1 至 64 个字符，不能包含换行。")
        }
        guard [2,4].contains(factor),(-30 ... -6).contains(targetLUFS),(-6 ... -0.1).contains(ceilingDB) else {
            throw LiveInputError("预设中的升频倍率或电平超出范围。")
        }
        p.spatial.normalize()
        p.spatial.canonicalizePortablePreferences()
        p.filter.normalize()
        if var f44 = p.filter44k { f44.normalize(); p.filter44k = f44 }
        if var f48 = p.filter48k { f48.normalize(); p.filter48k = f48 }
        return p
    }
    public func exported() throws -> Data {
        // Remove obsolete transport keys only after importing and migrating
        // legacy presets. Current authoritative DSP values remain in the file.
        let encoded = try JSONEncoder().encode(validated())
        guard var root = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var spatial = root["spatial"] as? [String: Any] else { return encoded }
        for key in ["yawSign", "erLevelDb", "erToneEnabled", "erToneFrequencyHz", "erToneGainDb",
                    "hfSoftenEnabled", "hfSoftenDb", "legacyNaturalCrossfeed", "roomPreference"] { spatial.removeValue(forKey: key) }
        if var next = spatial["next"] as? [String: Any] {
            next.removeValue(forKey: "mastering")
            spatial["next"] = next
        }
        root["spatial"] = spatial
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
    public static func imported(_ data:Data, existing:[Self]) throws -> Self {
        guard data.count<=fileLimit else { throw LiveInputError("预设文件不能超过 128 KB。") }
        guard let root=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let spatial=root["spatial"] as? [String:Any],spatial["layout"] != nil,
              spatial["enabled"] != nil,spatial["next"] != nil,
              let filter=root["filter"] as? [String:Any],filter["designMethod"] != nil else {
            throw LiveInputError("文件缺少完整的空间或滤波设置。")
        }
        var p=try JSONDecoder().decode(Self.self,from:data).validated()
        p.id=UUID()
        let original=p.name
        var i=2
        while existing.contains(where:{$0.name.localizedCaseInsensitiveCompare(p.name) == .orderedSame}) {
            let suffix=" (\(i))"
            p.name=String(original.prefix(64-suffix.count))+suffix
            i+=1
        }
        return p
    }
}
