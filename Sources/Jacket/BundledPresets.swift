import AppKit
import Foundation
import JacketCore

struct BundledPresetItem: Identifiable {
    let preset: ListeningPreset
    let fileName: String
    let fileURL: URL
    let category: String
    let tag: String
    let shortDescription: String

    var id: String { fileURL.path }
}

enum BundledPresets {
    private static var cachedItems: [BundledPresetItem]?
    private(set) static var lastSourceDirectory: URL?

    static func load(refresh: Bool = false) -> [BundledPresetItem] {
        if !refresh, let cachedItems { return cachedItems }
        let fm = FileManager.default
        for dir in candidateDirectories() {
            let entries = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let jsonNames = entries
                .filter { $0.lowercased().hasSuffix(".json") && !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var items: [BundledPresetItem] = []
            for name in jsonNames {
                let url = dir.appendingPathComponent(name)
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                let bytes = (try? handle.read(upToCount: ListeningPreset.fileLimit + 1)) ?? Data()
                try? handle.close()
                guard bytes.count <= ListeningPreset.fileLimit,
                      let preset = try? ListeningPreset.imported(bytes, existing: items.map(\.preset)),
                      let validated = try? preset.validated()
                else { continue }
                let info = metadata(forName: validated.name, fileName: url.deletingPathExtension().lastPathComponent)
                items.append(BundledPresetItem(
                    preset: validated,
                    fileName: url.lastPathComponent,
                    fileURL: url,
                    category: info.category,
                    tag: info.tag,
                    shortDescription: info.description
                ))
            }
            if !items.isEmpty {
                let sorted = items.sorted { a, b in
                    let ra = categoryRank(a.category), rb = categoryRank(b.category)
                    if ra != rb { return ra < rb }
                    return a.preset.name.localizedStandardCompare(b.preset.name) == .orderedAscending
                }
                cachedItems = sorted
                lastSourceDirectory = dir
                return sorted
            }
        }
        cachedItems = []
        lastSourceDirectory = nil
        return []
    }

    static func candidateDirectories() -> [URL] {
        let fm = FileManager.default
        var urls: [URL] = []
        if let res = Bundle.main.resourceURL {
            urls.append(res.appendingPathComponent("Presets", isDirectory: true))
        }
        urls.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Presets", isDirectory: true))
        let cwd = fm.currentDirectoryPath
        urls.append(URL(fileURLWithPath: cwd).appendingPathComponent("Resources/Presets", isDirectory: true))
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        urls.append(repoRoot.appendingPathComponent("Resources/Presets", isDirectory: true))
        urls.append(URL(fileURLWithPath: cwd).appendingPathComponent("Presets", isDirectory: true))
        urls.append(repoRoot.appendingPathComponent("Presets", isDirectory: true))
        var seen = Set<String>()
        return urls.filter { url in
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
            return exists && isDir.boolValue && seen.insert(url.path).inserted
        }
    }

    private static func categoryRank(_ category: String) -> Int {
        switch category {
        case "外部化": return 0
        case "保真": return 1
        case "中心结像": return 2
        case "影音沉浸": return 3
        case "极限外化": return 4
        default: return 5
        }
    }

    private static func metadata(forName name: String, fileName: String) -> (category: String, tag: String, description: String) {
        let upperName = name.uppercased()
        let upperFile = fileName.uppercased()
        let key = (upperName.hasPrefix("EXT") || upperName.hasPrefix("FID") || upperName.hasPrefix("CTR") || upperName.hasPrefix("CIN") || upperName.hasPrefix("OUT")) ? upperName : upperFile
        let category: String
        if upperName.hasPrefix("CIN") || upperFile.hasPrefix("CIN") {
            category = "影音沉浸"
        } else if upperName.hasPrefix("OUT") || upperFile.hasPrefix("OUT") {
            category = "极限外化"
        } else if upperName.hasPrefix("CTR") || upperFile.hasPrefix("CTR") {
            category = "中心结像"
        } else if upperName.hasPrefix("EXT") || name.contains("外部化") || upperFile.hasPrefix("EXT") {
            category = "外部化"
        } else if upperName.hasPrefix("FID") || name.contains("保真") || upperFile.hasPrefix("FID") {
            category = "保真"
        } else {
            category = "精选"
        }

        func prefixMatches(_ prefix: String) -> Bool {
            key.hasPrefix(prefix) || upperFile.hasPrefix(prefix)
        }

        if prefixMatches("CIN-1") {
            return (category == "精选" ? "影音沉浸" : category, "全景环绕 · 对白钉心",
                    "P2（收缩 0.22）+ 四向扩散 E6（±65° / ±128° 四点位、扩散度 0.95）+ 有效发送 Mid 0.42 / Side 1.00，L/C/R 相干中置 0.26 锚定对白；房间用 8 向 FDN 晚场（mediumHall 比例 1.75、FDN 设计低频 RT60 1.26 s、3.4 kHz 以上快衰减、晚场 −13 dB），低频有量、人声不糊。默认开分块流式渐进起播（适配长片）与 0.98× 头追；2× 升频 + 分家族 Halfband。留出集外部化维度分 92.8（EXT-1 为 71.1）、wrap 0.710、频谱误差 1.39 dB；代价是预准备成本高于纯 Apple 方案。")
        }
        if prefixMatches("OUT-1") {
            return (category == "精选" ? "极限外化" : category, "宽场外推 · 干净低回声",
                    "Wiener P2（收缩 0.20）+ 侧后独立点源 ±118° 与宽前角 ±55°，有效发送 Mid 0.32 / Side 1.00，关 L/C/R 避免低频被拉回正中；为消除稀疏 FDN 带来的离散回声，改用 Apple Reverb mediumHall 平滑混响（发送 0.25、电平 −23 dB，Apple 工厂混响不读 RT60）并保留完整干声直达（距离滚降 0）。默认 1.0× 世界锁定头追；2× 升频 + 分家族滤波。全新 18 首留出集实测：外部化维度分 98.7（EXT-1 为 71.1）、wrap 0.872，音节回声峰值比旧版降低约 29 dB（−30.2 dB，接近 EXT 的 −35.6 dB），C50 +2.29 dB，耳谱误差 2.07 dB，低频量感均值 +0.65 dB 且全场景饱满；原始响度与 EXT-1 相近（仅低约 1 dB）。")
        }
        if prefixMatches("EXT-1") {
            return (category == "精选" ? "外部化" : category, "稳健环绕外部化",
                    "稳健 Wiener 高保真分解配合四声道环绕环境床与前角 ±32° 外扩，有效发送 Mid 0.40 / Side 1.00，叠加轻量 Apple Reverb 房间（Apple Reverb smallRoom 工厂预设，房间发送 0.12、混响电平 −24 dB）与纯分解直通；留出实测 IACC 去相关更宽、梳状与干房统计持平；配套 Jacket 2× 升频（44.1k 族 Halfband 19kHz/120dB、48k 族 19kHz/140dB），默认开启头动追踪（灵敏度 2.0×）。")
        }
        if prefixMatches("EXT-2") {
            return (category == "精选" ? "外部化" : category, "P2 清透宽场",
                    "Wiener P2 强分离内核（环境漏入主声更少）配合四声道环绕环境床，有效发送 Mid 0.35 / Side 0.95，叠加轻量 Apple Reverb 房间（Apple Reverb smallRoom 工厂预设，房间发送 0.12、混响电平 −24 dB）与纯分解直通；去相关更宽同时梳状低；配套 Jacket 2× 升频（分源家族 Halfband 规格），默认开启头动追踪（灵敏度 2.0×）。")
        }
        if prefixMatches("FID-1") {
            return (category == "精选" ? "保真" : category, "经典 PCA 保真",
                    "经典 PCA 分解配合四向扩散参数声源映射（E6）与极低有效发送（Mid 0.12 / Side 0.30），基础分解直通、关房间，配套 Jacket 2× 升频（分源家族 Halfband 规格以保护 HRTF HQ 高频延伸）；极低染色、梳状显著低于旧预设。")
        }
        if prefixMatches("CTR-1") {
            return (category == "精选" ? "中心结像" : category, "人声钉心 · 干房低染色",
                    "协方差 v1 + 四声道环境床，开启纯 DSP 相干中置 L/C/R（比例 0.22），环境发送 Mid 0.08 / Side 0.35，前方张角 ±30°、干房；默认开启摄像头头动追踪（灵敏度 0.99×，快响应低延迟滤波 7 Hz / 平滑 0.85 / 预测 35 ms）。留出 12 首居中主唱曲验证：体检静态偏角 0.19°、头位锁定误差 2.52°、动态转头漂移 4.70°（不追踪时约 22°）；配套 2× 升频下中心偏移 0.22–0.37°、漂移 3.30–3.67°。")
        }
        if prefixMatches("CTR-2") {
            return (category == "精选" ? "中心结像" : category, "稳心宽场 · 轻混响补宽",
                    "协方差 v1 + 四声道环境床，开启相干中置 L/C/R（比例 0.26），高侧向环境发送补偿宽度（Mid 0.15 / Side 1.00）+ 轻量 Apple smallRoom 晚混响（发送 0.12、电平 −26 dB）；默认开启摄像头头动追踪（灵敏度 0.98×，7 Hz 滤波 / 预测 35 ms）。留出实测：体检偏角 0.13°、头位锁定 1.81°、漂移 4.59°，同时晚场 IACC 降至 0.43、宽度窄化仅 0.46 dB，外部化与包围感更强（湿声染色略高于干房 CTR-1）；配套 2× 升频下中心偏移 0.18–0.31°、漂移 3.25–3.40°。")
        }
        if prefixMatches("FID-2") {
            return (category == "精选" ? "保真" : category, "v1 置信保真",
                    "协方差 v1 开启主声置信保护，配合四向参数扩散与极低有效发送（Mid 0.12 / Side 0.30），基础分解直通、关房间，配套 Jacket 2× 升频（分源家族 Halfband 规格）；在 P/A 真实工作下保持高耳谱与低梳状保真。")
        }
        if key.hasPrefix("FID") || category == "保真" {
            return ("保真", "保真精选",
                    "以音色保真、定位准确与低失真为首要目标的评测精选搭配。")
        }
        return (category, "评测精选",
                "由 Jacket 评测与统筹寻优流程生成的参数组合；应用前可在确认框中查看与当前设置的差异。")
    }
}

enum PresetLibraryIO {
    static let storageKey = "jacket.presets.v1"

    static func currentData(defaults: UserDefaults = .standard) -> Data {
        defaults.data(forKey: storageKey) ?? Data()
    }

    static func read(defaults: UserDefaults = .standard) -> (presets: [ListeningPreset], readFailure: Bool) {
        let data = currentData(defaults: defaults)
        guard !data.isEmpty else { return ([], false) }
        do {
            let decoded = try JSONDecoder().decode([ListeningPreset].self, from: data).map { try $0.validated() }
            return (decoded, false)
        } catch {
            return ([], true)
        }
    }

    static func write(_ presets: [ListeningPreset], defaults: UserDefaults = .standard) throws {
        let encoded = try JSONEncoder().encode(presets)
        defaults.set(encoded, forKey: storageKey)
    }

    static func uniqueName(_ raw: String, existing: [ListeningPreset]) -> String {
        let cleaned = raw
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String((cleaned.isEmpty ? "预设" : cleaned).prefix(64))
        var candidate = base
        var index = 2
        while existing.contains(where: { $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) {
            let suffix = " (\(index))"
            candidate = String(base.prefix(64 - suffix.count)) + suffix
            index += 1
        }
        return candidate
    }

    @discardableResult
    static func saveIntoLibrary(_ preset: ListeningPreset, defaults: UserDefaults = .standard) throws -> String {
        let current = read(defaults: defaults)
        if current.readFailure {
            throw NSError(domain: "Jacket.PresetLibrary", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "预设库当前无法读取。为保护原始数据，请先在「参数预设」页导出原始备份并重建库。"
            ])
        }
        let name = uniqueName(preset.name, existing: current.presets)
        let validated = try renamedPreset(preset, to: name).validated()
        try write([validated] + current.presets, defaults: defaults)
        return validated.name
    }
}

func renamedPreset(_ preset: ListeningPreset, to name: String) -> ListeningPreset {
    ListeningPreset(
        name: name,
        spatial: preset.spatial,
        upsampling: preset.upsampling,
        factor: preset.factor,
        converter: preset.converter,
        filter: preset.filter,
        normalization: preset.normalization,
        targetLUFS: preset.targetLUFS,
        peakProtection: preset.peakProtection,
        ceilingDB: preset.ceilingDB
    )
}

func presetSummaryLine(_ p: ListeningPreset) -> String {
    let src = p.upsampling ? p.converter.title + " · " + String(p.converter == .jacket ? p.filter.effectiveUpsamplingFactor(p.factor) : p.factor) + "×" : "原采样率"
    let levels = p.normalization ? String(format: "%.1f LUFS", p.targetLUFS) : "不归一化"
    let peak: String
    if p.peakProtection {
        peak = String(format: "整曲峰值余量 · 前级目标 %.1f dBTP", p.ceilingDB)
    } else if p.normalization {
        peak = String(format: "无整曲峰值余量 · 响度衰减峰值护栏 %.1f dBTP", p.ceilingDB)
    } else {
        peak = "线性输出 · 无整曲峰值余量（Core Audio 后级承担余量）"
    }
    return [p.spatial.signalPath, src, levels, peak].joined(separator: " · ")
}

@MainActor
func makeCandidatePreset(_ candidate: SpatialEvaluatedCandidate, label: String? = nil, player: AudioPlayer) throws -> ListeningPreset {
    let desired = label ?? candidate.label
    if var preset = candidate.preset {
        preset.name = String(desired.prefix(64))
        return try preset.validated()
    }
    var container = player.listeningPreset(name: String(desired.prefix(64)))
    container.spatial = candidate.settings
    return try container.validated()
}

@MainActor
@discardableResult
func exportListeningPresetJSON(_ preset: ListeningPreset, onError: (String) -> Void = { _ in }) -> Bool {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = preset.name
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-") + ".json"
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    do {
        try preset.exported().write(to: url, options: .atomic)
        return true
    } catch {
        onError(error.localizedDescription)
        return false
    }
}

@MainActor
@discardableResult
func exportEncodableJSON<T: Encodable>(_ value: T, fileName: String, onError: (String) -> Void = { _ in }) -> Bool {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = fileName
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        return true
    } catch {
        onError(error.localizedDescription)
        return false
    }
}
