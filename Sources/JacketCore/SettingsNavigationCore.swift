import Foundation

public struct SettingsNavItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var symbol: String
    public var group: String
    public var summary: String
    public var legacyIDs: [String]
    public var terms: String

    public init(id: String, name: String, symbol: String, group: String, summary: String, legacyIDs: [String] = [], terms: String = "") {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.group = group
        self.summary = summary
        self.legacyIDs = legacyIDs
        self.terms = terms
    }

    public static let groups = ["聆听", "空间与测量", "设备与信号", "系统"]

    public static let all: [SettingsNavItem] = [
        .init(id: "home", name: "声音主页", symbol: "house", group: "聆听", summary: "听感目标一键选 · 宏观旋钮 · 实时生效链路", legacyIDs: [], terms: "主页 快速 推荐 外部化 保真 宽声场 结像 透明 人声 快捷 指南 目标"),
        .init(id: "presets", name: "参数预设", symbol: "bookmark", group: "聆听", summary: "内置精选预设 · 导入导出 · 安全差异提示", legacyIDs: [], terms: "预设 保存 搭配 导入 导出 JSON 内置 推荐 备份"),
        .init(id: "spatial", name: "空间调校", symbol: "cube.transparent", group: "空间与测量", summary: "主声分解与保护 · 环境发送与分频 · 前方布局与几何 · 房间声学", legacyIDs: ["advanced"], terms: "空间音频 声场 双音箱 自适应 M/S 分频 房间 混响 分解 P/A 环境路由 环绕"),
        .init(id: "binaural", name: "双耳与头动", symbol: "ear", group: "空间与测量", summary: "双耳渲染后端（HRTF HQ / PHASE）与 HRTF · 头动追踪来源、灵敏度与校准", legacyIDs: [], terms: "双耳 渲染 后端 HRTF HRTF HQ PHASE 自定义 HRIR BRIR 头动 头动追踪 转头 偏航 yaw 姿态 来源 校准 耳机 摄像头"),
        .init(id: "lab", name: "探针与评测", symbol: "scope", group: "空间与测量", summary: "预设体检评分 · 智能统筹寻优 · 方向与房间标定 · 链路检查", legacyIDs: ["probe"], terms: "探针 测量 评分 体检 寻优 优化 标定 扫描 ITD ILD IACC HRTF 转头 yaw 脉冲 频响"),
        .init(id: "output", name: "输出与电平", symbol: "headphones", group: "设备与信号", summary: "输出设备 · 独占 · 音量 · 峰值保护 · 响度", legacyIDs: ["basic", "levels"], terms: "输出 耳机 DAC 独占 hog 硬件 音量 采样率 LUFS 峰值 限幅 归一化 余量 响度"),
        .init(id: "src", name: "升频与滤波", symbol: "waveform", group: "设备与信号", summary: "2× / 4× FIR 与 Apple SRC · 相位与滤波曲线", legacyIDs: [], terms: "升频 SRC Kaiser 半带 插值 相位 滤波器 阻带 纹波 脉冲 频响 88.2 96"),
        .init(id: "live", name: "外部输入", symbol: "arrow.left.arrow.right", group: "设备与信号", summary: "接管其他 App 声音实时空间化 · 延迟与限制说明", legacyIDs: [], terms: "实时 外部输入 进程 Tap BlackHole IINA 浏览器 缓冲 时钟 回授"),
        .init(id: "status", name: "播放诊断", symbol: "waveform.path.ecg", group: "系统", summary: "实际执行链路 · 时钟一致性 · PCM 抽样 · 准备时间线", legacyIDs: [], terms: "诊断 链路 管线 耗时 准备 实时 JSON trace"),
        .init(id: "appearance", name: "外观", symbol: "paintpalette", group: "系统", summary: "深色 / 浅色与主题强调色", legacyIDs: [], terms: "主题 深色 浅色 颜色 外观"),
        .init(id: "about", name: "关于 Jacket", symbol: "info.circle", group: "系统", summary: "版本信息、开源许可与更新检查", legacyIDs: [], terms: "关于 版本 检查更新 GitHub 许可证")
    ]

    public static func canonicalPageID(_ raw: String) -> String {
        if all.contains(where: { $0.id == raw }) { return raw }
        if let item = all.first(where: { $0.legacyIDs.contains(raw) }) { return item.id }
        return "home"
    }

    public static func defaultAnchor(forLegacyID raw: String) -> String? {
        switch raw {
        case "levels": return "section:levels"
        default: return nil
        }
    }

    /// Maps legacy SpatialSettingsPanel keyword hits into the new Studio anchor.
    public static func anchor(forLegacyPanel panel: SpatialSettingsPanel) -> String {
        switch panel {
        case .overview: return "tier:simple"
        case .analysis: return "stage:paDecomposition"
        case .bands: return "stage:ambienceSend"
        case .scene: return "stage:frontAllocation"
        case .ambient: return "stage:ambienceSend"
        case .room: return "stage:roomAcoustics"
        case .renderer: return "stage:binauralRender"
        case .pose: return "stage:headTracking"
        }
    }
}

public struct SettingsSearchHit: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var breadcrumb: String
    public var pageID: String
    public var anchor: String?
    public var tier: SpatialSettingsTier?
    public var isParameter: Bool

    public init(id: String, title: String, breadcrumb: String, pageID: String, anchor: String?, tier: SpatialSettingsTier? = nil, isParameter: Bool = false) {
        self.id = id
        self.title = title
        self.breadcrumb = breadcrumb
        self.pageID = pageID
        self.anchor = anchor
        self.tier = tier
        self.isParameter = isParameter
    }
}

public enum SettingsSearchEngine {
    public static func search(_ rawQuery: String, limit: Int = 40) -> [SettingsSearchHit] {
        let words = rawQuery.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        struct Scored { var hit: SettingsSearchHit; var score: Int }
        var scored: [Scored] = []
        var seen = Set<String>()

        func allMatch(_ haystack: String) -> Bool {
            let lower = haystack.lowercased()
            return words.allSatisfy { lower.contains($0.lowercased()) }
        }
        func scoreFor(title: String, technical: String) -> Int {
            let lt = title.lowercased(), lq = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
            if lt == lq { return 1000 }
            if lt.hasPrefix(lq) { return 600 }
            if lt.contains(lq) { return 400 }
            if technical.lowercased().contains(lq) { return 220 }
            return 120
        }

        // 1. Top-level pages
        for item in SettingsNavItem.all {
            let hay = "\(item.name) \(item.group) \(item.summary) \(item.terms)"
            guard allMatch(hay) else { continue }
            let hit = SettingsSearchHit(id: "page:\(item.id)", title: item.name, breadcrumb: "\(item.group) › 页面", pageID: item.id, anchor: nil)
            let key = "\(hit.pageID)|\(hit.anchor ?? "")"
            if !seen.contains(key) { seen.insert(key); scored.append(Scored(hit: hit, score: scoreFor(title: item.name, technical: item.terms) - 40)) }
        }

        // 2. Lab feature destinations
        let labFeatures: [(String, String, String, String)] = [
            ("体检与评分", "预设体检 · 听感维度打分 · 并排对比", "lab:checkup", "评分 体检 打分 对比 评测 保真度 外部化 指标 雷达 排行榜 score 中心稳定 人声居中 偏角 头动漂移 LCR"),
            ("统筹寻优", "按目标自动组合算法与参数并留出验证", "lab:optimize", "寻优 优化 统筹 自动调参 搜索 最优 参数组合 optimizer"),
            ("方向扫描与转头对照", "HRTF 双耳脉冲 · ILD/ITD/IACC · 模拟转头", "lab:probe", "方向 扫描 转头 偏航 yaw 对照 频响 谱谷"),
            ("声场与房间标定", "声像分配误差 · 去相关 IACC · 房间 DRR/C80/RT60", "lab:probe", "标定 房间 声像分配 去相关 IACC 外部化网格"),
            ("链路检查", "分阶段能量快照 · Apple 标准脉冲测试", "lab:audit", "链路 检查 脉冲 能量 平面 诊断 audit"),
            ("曲库随机全链路实测", "从本地音乐库随机抽样 · 分解/布局/LCR/房间分阶段实测对比", "lab:corpus", "曲库 随机 真实歌曲 本地音乐 淘汰 精简 实测 曲库实测 LCR 房间 路由")
        ]
        for (title, sub, anchor, kw) in labFeatures {
            let hay = "\(title) \(sub) \(kw)"
            guard allMatch(hay) else { continue }
            let hit = SettingsSearchHit(id: "lab:\(anchor)", title: title, breadcrumb: "探针与评测 › \(sub)", pageID: "lab", anchor: anchor)
            let key = "\(hit.pageID)|\(anchor)"
            if !seen.contains(key) { seen.insert(key); scored.append(Scored(hit: hit, score: scoreFor(title: title, technical: kw) + 10)) }
        }

        // 3. Home goal cards & macros
        for goal in SpatialLabGoal.allCases {
            let hay = "\(goal.title) \(goal.detail) 主页 目标 一键 预设"
            guard allMatch(hay) else { continue }
            if goal == .centerLock {
                let hit = SettingsSearchHit(id: "lab:goal:centerLock", title: "目标视角：\(goal.title)", breadcrumb: "探针与评测 › 体检与对比 › 目标视角", pageID: "lab", anchor: "lab:checkup")
                if seen.insert(hit.id).inserted { scored.append(Scored(hit: hit, score: 305)) }
                continue
            }
            let anchor = "goal:\(goal.rawValue)"
            let hit = SettingsSearchHit(id: "goal:\(anchor)", title: "一键目标：\(goal.title)", breadcrumb: "声音主页 › 听感目标", pageID: "home", anchor: anchor)
            if seen.insert(hit.id).inserted { scored.append(Scored(hit: hit, score: 300)) }
        }
        for mk in SpatialMacroKey.allCases {
            let hay = "\(mk.title) \(mk.subtitle) 宏观 旋钮 快捷"
            guard allMatch(hay) else { continue }
            let hit = SettingsSearchHit(id: "macro:\(mk.rawValue)", title: mk.title, breadcrumb: "声音主页 › 宏观听感旋钮", pageID: "home", anchor: "macro:\(mk.rawValue)")
            if seen.insert(hit.id).inserted { scored.append(Scored(hit: hit, score: 280)) }
        }

        // 4. SpatialSettingsPanel legacy keyword compatibility
        if let p = SpatialSettingsPanel.matching(rawQuery) {
            let isBinauralPanel = (p == .renderer || p == .pose)
            let targetPage = isBinauralPanel ? "binaural" : "spatial"
            let pageName = isBinauralPanel ? "双耳与头动" : "空间调校"
            let hit = SettingsSearchHit(id: "panel:\(p.rawValue)", title: "\(pageName) · \(p.rawValue)", breadcrumb: "\(pageName) › \(SpatialSettingsTier.advanced.rawValue) 分组", pageID: targetPage, anchor: SettingsNavItem.anchor(forLegacyPanel: p), tier: .advanced)
            if seen.insert(hit.id).inserted { scored.append(Scored(hit: hit, score: 260)) }
        }

        // 5. Full parameter catalog (every parameter searchable, routed to visible tier & page)
        for d in SpatialDspHierarchy.parameterCatalog {
            let hay = "\(d.title) \(d.technical) \(d.stage.title) \(d.keywords) \(d.plainEffect)"
            guard allMatch(hay) else { continue }
            let pageID: String
            if d.isGlobalDSP {
                pageID = (d.stage == .upsampling) ? "src" : "output"
            } else if d.stage == .binauralRender || d.stage == .headTracking {
                pageID = "binaural"
            } else if d.stage == .spatialOutput {
                pageID = "output"
            } else {
                pageID = "spatial"
            }
            let targetTier: SpatialSettingsTier
            if d.key == "listeningPose" || d.key == "roomEnabledAcrossLayouts" || d.key == "sideAzimuthDeg" || d.key == "layout" || d.key == "next.backend" {
                targetTier = .simple
            } else {
                targetTier = d.tier
            }
            let crumb: String
            if d.isGlobalDSP {
                crumb = pageID == "src" ? "升频与滤波" : "输出与电平"
            } else if pageID == "binaural" {
                crumb = "双耳与头动 › \(d.stage.title)"
            } else if pageID == "output" {
                crumb = "输出与电平"
            } else {
                crumb = "空间调校 › \(d.stage.title)"
            }
            let anchor = (d.isGlobalDSP || d.stage == .spatialOutput) ? "param:\(d.key)" : (targetTier == .expert ? "expert:\(d.key)" : "param:\(d.key)")
            let hit = SettingsSearchHit(
                id: "param:\(d.key)",
                title: d.title,
                breadcrumb: crumb,
                pageID: pageID,
                anchor: anchor,
                tier: d.isGlobalDSP ? nil : targetTier,
                isParameter: true
            )
            if seen.insert(hit.id).inserted {
                scored.append(Scored(hit: hit, score: scoreFor(title: d.title, technical: d.technical)))
            }
        }

        return scored
            .sorted { a, b in a.score != b.score ? a.score > b.score : a.hit.title.localizedStandardCompare(b.hit.title) == .orderedAscending }
            .prefix(limit)
            .map(\.hit)
    }
}
