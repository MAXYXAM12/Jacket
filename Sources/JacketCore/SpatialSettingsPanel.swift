import Foundation

/// The segmented control and search use the same availability rules.
/// Looking up a hidden page must never implicitly enable a DSP stage.
public enum SpatialSettingsPanel: String, Identifiable, CaseIterable, Sendable {
    case overview = "概览", analysis = "P/A 分解", bands = "M/S 分频", scene = "声场"
    case ambient = "环境声", room = "房间", renderer = "渲染", pose = "头动"
    public var id: Self { self }

    public static func visible(in settings: SpatialSettings) -> [Self] {
        guard settings.enabled else { return [.overview] }
        let layout = settings.layout
        return allCases.filter { panel in
            switch panel {
            case .overview: return true
            case .analysis, .ambient: return layout == .adaptive
            case .bands: return layout == .msThree
            case .scene: return layout.hasPointSources
            case .room: return layout.supportsRoom
            case .renderer, .pose: return layout.usesHeadTracking
            }
        }
    }

    private var keywords: String {
        switch self {
        case .overview: return "起播 分块 Crossfeed 快捷 独听"
        case .analysis: return "PA APES Wiener NMF WPE 乐器辅助 Music Understanding 主声保护 方向聚焦"
        case .bands: return "MS 频段"
        case .scene: return "几何 距离 中置 声源方位 双音箱"
        case .ambient: return "扩散 环境发送 Mid Side 去相关"
        case .room: return "早反射 晚混响 FDN RT60 镜像"
        case .renderer: return "HRTF PHASE HRIR BRIR HpTF 限幅"
        case .pose: return "追踪 校准 yaw 摄像头"
        }
    }

    public static func matching(_ query: String) -> Self? {
        let words = query.split(whereSeparator:\.isWhitespace)
        guard !words.isEmpty else { return nil }
        return allCases.first { item in
            let index = "空间音频 " + item.rawValue + " " + item.keywords
            return words.allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
        }
    }
}
