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
        default: return 2
        }
    }

    private static func metadata(forName name: String, fileName: String) -> (category: String, tag: String, description: String) {
        let upperName = name.uppercased()
        let upperFile = fileName.uppercased()
        let key = (upperName.hasPrefix("EXT") || upperName.hasPrefix("FID")) ? upperName : upperFile
        let category: String
        if upperName.hasPrefix("EXT") || name.contains("外部化") || upperFile.hasPrefix("EXT") {
            category = "外部化"
        } else if upperName.hasPrefix("FID") || name.contains("保真") || upperFile.hasPrefix("FID") {
            category = "保真"
        } else {
            category = "精选"
        }

        func prefixMatches(_ prefix: String) -> Bool {
            key.hasPrefix(prefix) || upperFile.hasPrefix(prefix)
        }

        if prefixMatches("EXT-1") {
            return (category.isEmpty ? "外部化" : category, "首选外部化",
                    "Wiener P2 高分离分解配合世界坐标环境床与极轻小房间混响；前方干净、音色透明，宽场与结像兼顾的日常首选。")
        }
        if prefixMatches("EXT-2") {
            return (category == "精选" ? "外部化" : category, "强头外包裹",
                    "P2 配合分频扩散、分频镜像反射与低电平独立晚混响；侧后能量与头外包裹感最强，适合现场与影视配乐。")
        }
        if prefixMatches("EXT-3") {
            return (category == "精选" ? "外部化" : category, "瞬态厅堂边界",
                    "P2 配合分频扩散与克制的小房间 Apple Reverb，高起音保护保留打击与拨弦锐度；适合在意厅堂边界又要求清晰度的录音。")
        }
        if key.hasPrefix("EXT") || category == "外部化" {
            return ("外部化", "外部化精选",
                    "经留出集验证的数字域评测外部化搭配；建议配合「探针与评测」或等响盲听确认个人偏好。")
        }
        if prefixMatches("FID-1") {
            return (category == "精选" ? "保真" : category, "保真首选",
                    "P2 高分离分解配合 ±98° 侧后点声源并关闭人工房间，采用原生采样率直通（不做 SRC）；算法分离驱动的低染色还原。")
        }
        if prefixMatches("FID-2") {
            return (category == "精选" ? "保真" : category, "温和外推",
                    "独立 Crossfeed 轻度修正（−20 dB 馈送、0.41 ms 延迟、2.3 kHz 低通）并关闭升频；梳状染色极低，缓解耳机硬偏贴耳。")
        }
        if prefixMatches("FID-3") {
            return (category == "精选" ? "保真" : category, "精细解析",
                    "P2 干房分解配合低电平世界坐标环境床，原生采样率直通且不开 NMF/WPE；等响频响误差最小、分离与保真双高。")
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
        peak = "无整曲峰值余量"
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
