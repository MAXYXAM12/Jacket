import Foundation

public enum SpatialDspStageID: String, Codable, CaseIterable, Sendable {
    case decode
    case upsampling
    case staticLevel
    case paDecomposition
    case paRefinement
    case ambienceSend
    case frontAllocation
    case roomAcoustics
    case binauralRender
    case headTracking
    case spatialOutput

    public var code: String {
        switch self {
        case .decode: return "L0"
        case .upsampling: return "L1"
        case .staticLevel: return "L2"
        case .paDecomposition: return "L3"
        case .paRefinement: return "L4"
        case .ambienceSend: return "L5"
        case .frontAllocation: return "L6"
        case .roomAcoustics: return "L7"
        case .binauralRender: return "L8"
        case .headTracking: return "L9"
        case .spatialOutput: return "L10"
        }
    }

    public var title: String {
        switch self {
        case .decode: return "解码与声道"
        case .upsampling: return "升频与采样率转换"
        case .staticLevel: return "干声电平预处理"
        case .paDecomposition: return "主声 / 环境分解"
        case .paRefinement: return "精修与乐器辅助"
        case .ambienceSend: return "环境发送与分频"
        case .frontAllocation: return "前方布局与几何"
        case .roomAcoustics: return "房间声学"
        case .binauralRender: return "双耳渲染"
        case .headTracking: return "头动与听者姿态"
        case .spatialOutput: return "余量与后级限幅"
        }
    }
}

public enum SpatialDspStageState: String, Codable, Sendable {
    case active
    case partial
    case bypassed
    case fallback
    case unavailable
}

public struct SpatialDspStageReport: Identifiable, Codable, Equatable, Sendable {
    public var id: SpatialDspStageID { stageID }
    public var stageID: SpatialDspStageID
    public var code: String
    public var title: String
    public var state: SpatialDspStageState
    public var summary: String
    public var flow: String
    public var warnings: [String]
    public var inactiveReasons: [String: String]
    public var liveSupported: Bool

    public init(stageID: SpatialDspStageID, state: SpatialDspStageState, summary: String, flow: String, warnings: [String] = [], inactiveReasons: [String: String] = [:], liveSupported: Bool = true) {
        self.stageID = stageID
        self.code = stageID.code
        self.title = stageID.title
        self.state = state
        self.summary = summary
        self.flow = flow
        self.warnings = warnings
        self.inactiveReasons = inactiveReasons
        self.liveSupported = liveSupported
    }
}

public enum SpatialSettingsTier: String, Codable, CaseIterable, Sendable {
    case simple, advanced, expert

    public var title: String {
        switch self {
        case .simple: return "简洁"
        case .advanced: return "进阶"
        case .expert: return "专家"
        }
    }
}

public struct SpatialParameterDescriptor: Identifiable, Sendable {
    public var id: String { key }
    public var key: String
    public var title: String
    public var technical: String
    public var stage: SpatialDspStageID
    public var tier: SpatialSettingsTier
    public var unit: String
    public var minValue: Double?
    public var maxValue: Double?
    public var plainEffect: String
    public var interaction: String
    public var keywords: String
    public var isGlobalDSP: Bool

    public init(key: String, title: String, technical: String, stage: SpatialDspStageID, tier: SpatialSettingsTier, unit: String = "", minValue: Double? = nil, maxValue: Double? = nil, plainEffect: String, interaction: String = "", keywords: String = "", isGlobalDSP: Bool = false) {
        self.key = key
        self.title = title
        self.technical = technical
        self.stage = stage
        self.tier = tier
        self.unit = unit
        self.minValue = minValue
        self.maxValue = maxValue
        self.plainEffect = plainEffect
        self.interaction = interaction
        self.keywords = keywords
        self.isGlobalDSP = isGlobalDSP
    }
}

public enum SpatialDspHierarchy {
    public static let parameterCatalog: [SpatialParameterDescriptor] = [
        .init(key: "enabled", title: "空间音频开关", technical: "总空间处理开关 enabled", stage: .decode, tier: .simple, plainEffect: "关闭后输出原始立体声（Crossfeed 也不生效）。", keywords: "旁路 直通 关闭 bypass stereo"),
        .init(key: "layout", title: "空间方案", technical: "渲染布局 SpatialLayout", stage: .decode, tier: .simple, plainEffect: "决定整条的信号拓扑：虚拟双音箱、自适应空间增强、M/S 三路、环境床或独立 Crossfeed。", keywords: "模式 布局 layout 双音箱 M/S 自适应 环境床 crossfeed"),
        .init(key: "upsampling", title: "启用升频", technical: "升频总开关 dsp.upsampling", stage: .upsampling, tier: .simple, plainEffect: "将 44.1/48 kHz 音源升频到 2×（或 4×）采样率后再处理。", keywords: "SRC 采样率 96k 88.2k", isGlobalDSP: true),
        .init(key: "converter", title: "转换器", technical: "SRCMode dsp.srcMode", stage: .upsampling, tier: .advanced, plainEffect: "Jacket 自研多相 FIR 或 Apple Mastering/Normal/最小相位转换器。", keywords: "SRC 滤波 FIR Apple Mastering", isGlobalDSP: true),
        .init(key: "factor", title: "升频倍率", technical: "upsamplingFactor 2× / 4×", stage: .upsampling, tier: .advanced, minValue: 2, maxValue: 4, plainEffect: "对 44.1 或 48 kHz 家族信号按 2 或 4 倍升频；其它源采样率保持原率。", keywords: "2x 4x 倍率 176.4 192", isGlobalDSP: true),
        .init(key: "designSpec", title: "滤波器规格", technical: "FilterDesignSpec 通带/阻带/纹波/相位/方法", stage: .upsampling, tier: .expert, plainEffect: "控制 FIR 截止边沿、阻带衰减、通带纹波与相位类型。", interaction: "半带与 Apodizing 锁定线性相位；非线性相位或非多相插值不支持 4×。非整数倍率（如固定 96 kHz）自动回退 Kaiser 多相。", keywords: "Kaiser 半带 等波纹 高斯 最小相位 线性相位 阻带 纹波 FIR", isGlobalDSP: true),

        .init(key: "peakProtection", title: "整曲峰值余量", technical: "peakProtection 静态前级衰减", stage: .staticLevel, tier: .advanced, plainEffect: "测量整曲真峰，只做一次性纯线性整体衰减（不压缩动态，实测增益对齐 SNR 143.7 dB），但实测热母带会被压低约 11.85 dB。", interaction: "开启时需整曲准备完才起播（关闭渐进起播）并带来明显响度落差；若 Jacket 之后 Core Audio 已有充足数字衰减，可保持关闭（内置精选预设均关闭）。", keywords: "峰值保护 真峰 true peak 余量 headroom", isGlobalDSP: true),
        .init(key: "ceilingDb", title: "峰值天花板", technical: "ceilingDb 峰值上限 dBTP", stage: .staticLevel, tier: .advanced, unit: " dB", minValue: -6, maxValue: -0.1, plainEffect: "前级峰值余量与自定义 HRIR 限幅的目标上限。Apple 空间图的后级 Peak Limiter 使用组件自身阈值。", keywords: "上限 ceiling 天花板 dBTP", isGlobalDSP: true),
        .init(key: "normalization", title: "响度向下归一", technical: "normalizationEnabled 目标 LUFS", stage: .staticLevel, tier: .advanced, plainEffect: "响度高于目标时整体降到目标 LUFS；比目标安静的曲目保持原样不提升。", keywords: "响度 LUFS 归一化 音量一致", isGlobalDSP: true),

        .init(key: "primaryAmbientAlgorithm", title: "分解算法族", technical: "PrimaryAmbientAlgorithm", stage: .paDecomposition, tier: .expert, plainEffect: "协方差模型（可选 v1 / P2 / APES 版本）、经典 PCA 或稳健 Wiener；真实曲库开发/留出集实测各有侧重，没有单一算法在保真与外部化上全面最强。", interaction: "协方差 v1 均衡且兼容实时输入；P2 环境抽取份额强、正前方环境串音抑制较好，但会把更多宽干声送进环境、干声频谱染色更高；APES 干声频谱保真较好；经典 PCA 与稳健 Wiener 在开发/留出集上也有各自速度与 X（外部化）特点。", keywords: "PCA Wiener 协方差 分解算法"),
        .init(key: "modelVersion", title: "分解模型版本", technical: "modelVersion v1 / P2 / APES / E4", stage: .paDecomposition, tier: .advanced, plainEffect: "v1 均衡保声像且兼容实时输入；P2 环境抽取份额强、正前方环境串音抑制较好，但会把更多宽干声送进环境、干声频谱染色更高；APES 用声道间方向与相位约束做修正，干声频谱保真较好。", interaction: "仅协方差算法且非 PHASE 时生效；真实曲库实测各版本在 F（保真）与 X（外部化）上互有取舍，并非某一版本全面领先。P2 的基础声像曲线固定；PHASE 强制回退 v1。实时外部输入忽略此版本统一跑在线 v1 公式。", keywords: "v1 P2 Wiener APES 参数化 模型 pa-param-wiener pa-ase-prior"),
        .init(key: "adaptiveAmbientBlend", title: "总环境发送系数（内部冗余维度）", technical: "adaptiveAmbientBlend P/A 环境总量因子", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "实际环境总线增益由 blend×midSend 与 blend×sideSend 两个乘积决定，因此 blend 与 Mid/Side 比值并非三个独立自由度。", interaction: "调到 0 会彻底旁路 P/A 分解；非零时只与 Mid/Side 发送形成乘积。日常可直接使用两个有效发送滑块：编辑有效发送时保持本系数不变（仅当目标超出当前比值范围时才上调本系数）。", keywords: "环境量 总发送 blend 旁路 干湿"),
        .init(key: "effectiveMidSend", title: "共同成分送入环境比例", technical: "effectiveAmbientMidSend = blend × midSend", stage: .ambienceSend, tier: .simple, minValue: 0, maxValue: 1, plainEffect: "控制环境估计中的中央（Mid）成分有多少被送到环绕/环境声路。调低让人声与环境更容易分开；调高会把更多中央信息推到外围。", interaction: "这是「送往环境」的比例而非音量提升：未送出的部分全部留在前方。与有效 Side 发送共同决定 blend。", keywords: "Mid 中置 人声 中央 环境发送 midSend"),
        .init(key: "effectiveSideSend", title: "差异成分送入环境比例", technical: "effectiveAmbientSideSend = blend × sideSend", stage: .ambienceSend, tier: .simple, minValue: 0, maxValue: 1, plainEffect: "控制环境估计中的侧向（Side）成分送入环境总线的比例，直接影响侧后包围感。", interaction: "Mid 与 Side 同时为 0 时环境总线静音，但分解仍在运行（不触发 P/A 旁路）。", keywords: "Side 侧向 宽度 环境发送 sideSend"),

        .init(key: "stabilizeCenter", title: "稳定中央声像", technical: "stabilizeCenter 中央权重保护", stage: .paDecomposition, tier: .advanced, plainEffect: "减少居中声源（通常是人声或主旋律）被当作环境声抽走的倾向。", keywords: "中央 居中 人声 center"),
        .init(key: "primaryImagePreservation", title: "声像保真", technical: "primaryImagePreservation 矩阵/标量 Wiener 混合系数", stage: .paDecomposition, tier: .simple, minValue: 0, maxValue: 1, plainEffect: "在纯矩阵 Wiener 环境与标量保护之间折中，数值越高越保留原始声像和干声形态。仅 v1（spatial-stack-v1）与 APES 分解器读取；Wiener P2、稳健 Wiener 与经典 PCA 不读取。", interaction: "P2 基础掩膜固定且不读此项，P2 下只作用于后续聚焦/发送去相关条件；ip=1 会把方向聚焦、目标协方差去相关全部清零。", keywords: "声像保真 图像保真 人声保护 image preservation"),
        .init(key: "primaryTransientProtection", title: "起音保护", technical: "primaryTransientProtection 瞬态保护", stage: .paDecomposition, tier: .advanced, minValue: 0, maxValue: 1, plainEffect: "起音保护滑块：真实曲库全链路下在 0.3–0.95 行程内 F 变化小于 0.02 分，属低灵敏度精调项（保留专家微调，不宜指望它大幅改变保真）。", interaction: "协方差模型与稳健 Wiener 读取，经典 PCA 不读取。", keywords: "瞬态 起音 鼓 transient attack"),
        .init(key: "primaryBassProtection", title: "低频保护", technical: "primaryBassProtection 80–220 Hz 保护", stage: .paDecomposition, tier: .advanced, minValue: 0, maxValue: 1, plainEffect: "低频保护滑块：真实曲库全链路下在 0.25–0.92 行程内 F 变化小于 0.02 分，属低灵敏度精调项（保留专家微调，不宜夸大作用）。", interaction: "协方差模型与稳健 Wiener 读取，经典 PCA 不读取。", keywords: "低频 贝斯 bass 低频泄漏"),
        .init(key: "primaryImbalanceConstraint", title: "声道不平衡约束", technical: "primaryImbalanceConstraint 稳健 Wiener 专用", stage: .paDecomposition, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "仅稳健 Wiener 分解器使用的去偏证据强度。", keywords: "imbalance 不平衡 稳健 Wiener"),
        .init(key: "primaryAmbientLearning", title: "环境协方差学习", technical: "primaryAmbientLearning B(f) 学习权重", stage: .paDecomposition, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "控制从低相干片段学习环境协方差模板 B(f) 的强度；0 退化为单位阵假设。", interaction: "协方差模型族有效；实时在线分析使用 1.5 s 指数滑动学习。", keywords: "学习 协方差 B(f) learning"),
        .init(key: "primaryStatisticalShrinkage", title: "统计置信收缩", technical: "primaryStatisticalShrinkage 置信收缩", stage: .paDecomposition, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "在统计证据不足的频点上向保守掩膜收缩，减少随机误判带来的水声/金属声伪影。仅协方差模型族（v1/P2/APES）读取，经典 PCA 与稳健 Wiener 不读取。", interaction: "真实曲库开发/留出集一致显示偏低收缩（0.2–0.4）耳频谱误差更小、保真分更高（约 +3.5），0.9 高收缩反而降低保真。", keywords: "统计 置信 收缩 shrinkage 水声 伪影"),

        .init(key: "next.refinement", title: "残差精修", technical: "NMF/EM 与 WPE RefinementMode", stage: .paRefinement, tier: .advanced, plainEffect: "在基础 P/A 之后用空间类别 EM（NMF）或加权预测误差（WPE）进一步提取环境，同时可能带来相位与起音伪影。", interaction: "仅协方差模型本地播放/导出支持；独立中置必须开 NMF；实时输入强制关闭。", keywords: "NMF EM WPE 去混响 精修 refinement"),
        .init(key: "next.sustainProtectionEnabled", title: "持续音保护", technical: "protectSustains WPE 谐波保护", stage: .paRefinement, tier: .expert, plainEffect: "减少 WPE 对持续乐音（弦乐、人声长音）的误削。", keywords: "sustain 持续音 WPE 谐波"),
        .init(key: "next.multiResolution", title: "多分辨率分析", technical: "next.multiResolution 长短窗协方差", stage: .paRefinement, tier: .expert, plainEffect: "用多档 STFT 窗长分别跟踪低频方向与高频瞬态；真实曲库测试中 F 下降约 1.5 分、收益不明确。", interaction: "仅 v1（spatial-stack-v1）协方差模型生效（v1 专属）；P2/APES 与实时输入不生效。保留兼容与专家对照，不建议新预设默认开启。", keywords: "多分辨率 多尺度 multiresolution multiscale"),
        .init(key: "next.confidenceProtectionEnabled", title: "主声置信保护", technical: "protectConfidence 120–800 Hz 残余保护", stage: .paRefinement, tier: .expert, plainEffect: "保护 120–800 Hz 中低置信频段，减少中频主体被误抽。", interaction: "仅 v1 协方差模型生效。", keywords: "置信保护 confidence 120 800"),
        .init(key: "directionalFocus", title: "方向聚焦", technical: "directionalFocus jacketFocus", stage: .paRefinement, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "把近似共线的主声残余轻微向共同主轴收拢。", interaction: "实际有效值为 directionalFocus × (1 − 声像保真²)；仅在 v1 或开启精修时生效。", keywords: "方向聚焦 focus 主轴"),
        .init(key: "next.understand", title: "乐器活动引导", technical: "Music Understanding 人声/鼓/贝斯曲线", stage: .paRefinement, tier: .advanced, plainEffect: "用 Apple 系统乐器活动曲线调节环境发送（不分离音轨）：人声活跃时 Mid 发送最多再降 32%，鼓/贝斯再共同降最多 20%，少抽的部分留在前级主声总线。", interaction: "12 首真实整曲对照实测：开启后平均发送约降 1.3–1.7 dB，但相对「静态把发送降到相同均值」核心频谱/梳状差异多在 0.000–0.003 dB（95% CI 跨 0），没有稳定的动态专属收益，且需整曲乐器分析增加准备耗时。故不进内置预设，仅作个人口味工具；实时输入关闭。", keywords: "乐器 人声 鼓 贝斯 Music Understanding AI 引导"),
        .init(key: "experiments.stateSpacePrior", title: "状态空间先验（E7）", technical: "stateSpacePrior 三状态 Kalman 平滑", stage: .paRefinement, tier: .expert, plainEffect: "用三状态平滑先验（平衡、相干度、环境占比）调节协方差估计；但真实曲库全链路实测 F 下降约 3.85 分、纯干声漏入环境恶化约 6.7 dB。", interaction: "仅保留旧预设兼容，不建议新预设开启（DSP 仍按存储开关原样传入模型，便于旧预设复现）。", keywords: "E7 Kalman 状态空间 先验 stateSpacePrior"),
        .init(key: "experiments.refineContinuity", title: "跨窗连续性（E3）", technical: "refineContinuity / crossWindowPriorBlend", stage: .paRefinement, tier: .expert, plainEffect: "在分块/精修路径中混合相邻窗口的环境先验与 NMF 字典锚定，减少窗间标签跳变。", keywords: "E3 连续性 跨窗口 接缝"),
        .init(key: "streamingAnalysis", title: "流式分块分析", technical: "streamingAnalysis WindowedPreparation", stage: .paRefinement, tier: .expert, plainEffect: "按重叠窗口局部做 P/A 与精修并边算边播，替代整曲全局统计。", interaction: "需协方差 P/A 激活且非 PHASE；开启整曲峰值余量时会抑制渐进起播。", keywords: "流式 分块 渐进起播 streaming"),

        .init(key: "next.midSend", title: "Mid 相对发送比", technical: "next.midSend（0…1）", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "总环境发送内部 Mid 与 Side 的相对配比；界面上直接调有效共同成分发送即可。", keywords: "midSend Mid"),
        .init(key: "next.sideSend", title: "Side 相对发送比", technical: "next.sideSend（0…1）", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "总环境发送内部 Side 的相对配比；界面上直接调有效差异成分发送即可。", keywords: "sideSend Side"),
        .init(key: "next.covarianceStrength", title: "目标协方差（去相关）", technical: "covarianceStrength / 目标相干度", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "降低残差声道间相关性；但多模型真实曲库测试中开启协方差去相关对 F/X 影响小于约 0.1 分，实测收益极微。", interaction: "实际乘 (1 − 声像保真)。残余级与分频发送级二选一：开启分频发送协方差时残余级自动清零，绝不重复去相关；非 v1 模型只能走分频发送级。", keywords: "协方差 去相关 相干性 decorrelation IACC covariance"),
        .init(key: "next.directionalSendCovarianceEnabled", title: "分频发送级去相关", technical: "directionalSendCovarianceEnabled", stage: .ambienceSend, tier: .expert, plainEffect: "把去相关放到分频扩散发送之后处理；多模型真实曲库测试中开启协方差去相关对 F/X 影响小于约 0.1 分，实测收益极微。", interaction: "需分频扩散、扩散量 > 0、声像保真 < 1。", keywords: "发送级去相关 directionalSend"),
        .init(key: "next.ambient", title: "环境形态", technical: "AmbientRoute 环境路由", stage: .ambienceSend, tier: .advanced, plainEffect: "决定抽出的环境声送往哪里。常规三项：四声道环绕环境床（宽环绕低梳状）、侧后独立点声源（离散侧后点位）、四向扩散（配合参数声源映射）。分频扩散与双声道环境床保留旧预设解码兼容。", interaction: "分频扩散普通发送下被四向扩散+参数映射支配；双声道环境床固定在正前 ±30°，与前方主声对同为 30° 时 l+y_sent=x 把 P/A 完全抵消成纯直通（实测 SNR 140.6 dB），故两者移出常规选择。PHASE 强制两点声源；仅自适应方案消费此项。", keywords: "环境形态 路由 扩散 环境床 四向 分频 points diffuse multiband"),
        .init(key: "next.ambientAngle", title: "侧后环境角", technical: "next.ambientAngle（90–165°）", stage: .ambienceSend, tier: .simple, unit: "°", minValue: 90, maxValue: 165, plainEffect: "第一对环境点声源相对正前方的夹角。角度越大越靠侧后方，通常更容易把头内声像推到头外。", keywords: "环境角 侧后 110 角度 ambientAngle"),
        .init(key: "next.diffusionAmount", title: "扩散强度", technical: "next.diffusionAmount", stage: .ambienceSend, tier: .advanced, minValue: 0, maxValue: 1, plainEffect: "控制分频扩散的强度（在四向扩散+参数化分配下控制目标相干度旋转）。", interaction: "分频扩散下调到 0 会旁路扩散器，只保留第一对侧后方向；同时跳过发送级协方差。", keywords: "扩散 diffusion spread 去相关强度"),
        .init(key: "next.diffusionAdaptive", title: "自适应扩散", technical: "next.diffusionAdaptive", stage: .ambienceSend, tier: .expert, plainEffect: "根据输入相关度自动调整扩散配比，开启瞬态门控避免起音被涂抹。", keywords: "自适应扩散 adaptive"),
        .init(key: "next.diffusionLowMid", title: "中低频扩散上限", technical: "next.diffusionLowMid", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "限制低频段的最大扩散量，保护低频紧实度。", keywords: "低频扩散 lowMid"),
        .init(key: "next.diffusionTransient", title: "扩散瞬态保护", technical: "next.diffusionTransient", stage: .ambienceSend, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "起音尖峰时快速收小扩散强度，保留打击乐锐度。", keywords: "扩散瞬态 transient guard"),
        .init(key: "experiments.parametricScene", title: "参数化声源分配（E6）", technical: "parametricScene 正交矩阵映射", stage: .ambienceSend, tier: .expert, plainEffect: "用正交归一矩阵替代传统分配规则；真实曲库实测在四向扩散路由上显著提升保真（留出集 F 提升约 7 分）。", interaction: "需 P/A 激活、非 PHASE 且环境路由为四向扩散（.diffuse）才在 DSP 生效；单独五方向前方已停用（实测 F 下降约 3–4 分、耳频谱误差增大），分频扩散/环境床/点声源路由不走此开关。存储开关保留不改写，由 canUseParametricScene 自动旁路。", keywords: "E6 参数化 正交 矩阵 parametric"),

        .init(key: "sideAzimuthDeg", title: "前方音箱夹角", technical: "sideAzimuthDeg 单侧方位角（±°）", stage: .frontAllocation, tier: .simple, unit: "°", minValue: 0, maxValue: 90, plainEffect: "左右前方虚拟音箱相对正前方的半角，例如 30 表示 ±30° 标准立体声摆位。太小结像挤在中间，太大容易中间塌陷。", keywords: "音箱角度 夹角 方位角 几何 speaker angle"),
        .init(key: "speakerRadiusMeters", title: "声源基准距离", technical: "speakerRadiusMeters（米）", stage: .frontAllocation, tier: .advanced, unit: " m", minValue: 0.3, maxValue: 5, plainEffect: "虚拟音箱离听者的参考半径，影响点声源 HRTF 距离线索与近讲效应。", keywords: "距离 半径 远近 distance radius"),
        .init(key: "sideDistanceFactor", title: "侧源距离倍数", technical: "sideDistanceFactor", stage: .frontAllocation, tier: .expert, minValue: 0.3, maxValue: 3, plainEffect: "分别缩放 L/R/环境点/镜像源的距离倍数。", keywords: "距离倍数 distance factor"),
        .init(key: "distanceReferenceMeters", title: "距离衰减参考距离", technical: "distanceReferenceMeters", stage: .frontAllocation, tier: .expert, unit: " m", minValue: 0.2, maxValue: 10, plainEffect: "反比距离模型的参考距离，此处增益为 1。", keywords: "参考距离 reference"),
        .init(key: "distanceRolloffFactor", title: "距离滚降系数", technical: "distanceRolloffFactor", stage: .frontAllocation, tier: .expert, minValue: 0, maxValue: 4, plainEffect: "距离越远衰减越快的程度；0 表示关闭距离衰减（远近不随距离变化）。", keywords: "滚降 rolloff 距离衰减"),
        .init(key: "sideElevationMeters", title: "声源高度", technical: "sideElevationMeters（米）", stage: .frontAllocation, tier: .expert, unit: " m", minValue: -1, maxValue: 1, plainEffect: "点声源相对耳平面的垂直高度。", keywords: "高度 elevation"),
        .init(key: "centerElevationMeters", title: "中置高度", technical: "centerElevationMeters（仅非独立中置 M/S）", stage: .frontAllocation, tier: .expert, unit: " m", minValue: -1, maxValue: 1, plainEffect: "M/S 三路中 Mid 点声源的垂直高度（独立中置与五方向下改用侧声源高度）。", keywords: "中置高度 center elevation"),
        .init(key: "centerDistanceFactor", title: "中置距离倍数", technical: "centerDistanceFactor（非独立中置）", stage: .frontAllocation, tier: .expert, minValue: 0.3, maxValue: 3, plainEffect: "M/S 三路 Mid 声源相对基准半径的距离倍数。", keywords: "中置距离 center distance"),
        .init(key: "next.fiveDirections", title: "五方向前方布局", technical: "frontLayout = .five（fiveFront）", stage: .frontAllocation, tier: .advanced, plainEffect: "把主声连续分配到正前、左右半角与外侧共 5 个总线，让宽声像乐器有更平滑的方位过渡。", interaction: "需协方差 P/A 激活且非 PHASE；与独立中置互斥。", keywords: "五方向 宽声场 five directions"),
        .init(key: "next.independentCenter", title: "独立中置 L/C/R", technical: "frontLayout = .center（lcrEnabled）", stage: .frontAllocation, tier: .advanced, plainEffect: "把稳定居中的成分分配到正前方中置音箱，减少串音造成的中心模糊。", interaction: "必须开启 NMF/EM 精修、中置分配 > 0、协方差 P/A 激活且非 PHASE；关闭 NMF 立即退回双音箱。", keywords: "独立中置 LCR 中置 center"),
        .init(key: "next.centerAllocation", title: "中置分配比例", technical: "next.centerAllocation（lcrAmount）", stage: .frontAllocation, tier: .advanced, minValue: 0, maxValue: 1, plainEffect: "从 L/R 中抽出多少稳定中央成分交给独立中置总线。", keywords: "中置分配 center amount"),
        .init(key: "centerGain", title: "Mid 总电平", technical: "centerGain（M/S）", stage: .frontAllocation, tier: .advanced, minValue: 0, maxValue: 2.5, plainEffect: "M/S 三路方案中共同成分（Mid）进入中央点声源的线性增益。", keywords: "Mid 增益 centerGain"),
        .init(key: "sideGain", title: "Side 总电平", technical: "sideGain（M/S）", stage: .frontAllocation, tier: .advanced, minValue: 0, maxValue: 3, plainEffect: "M/S 三路方案中差异成分（Side）合成后的总线性增益。", keywords: "Side 增益 sideGain"),
        .init(key: "bassMonoEnabled", title: "低频单声道化", technical: "bassMonoEnabled（M/S）", stage: .ambienceSend, tier: .advanced, plainEffect: "把分频点以下的 Side 全部归零，让低频牢牢锁在正前方，减少低频外飘。", keywords: "低频单声道 bass mono"),
        .init(key: "bassMonoHz", title: "低频单声道频率", technical: "bassMonoHz（40–300 Hz）", stage: .ambienceSend, tier: .advanced, unit: " Hz", minValue: 40, maxValue: 300, plainEffect: "M/S 第一段分频点；低于此频率的 Side 被单声道化（或按低频增益缩放）。", keywords: "分频点 bass 140 Hz"),
        .init(key: "sideMidCrossoverHz", title: "低中频分界", technical: "sideMidCrossoverHz（500–8000 Hz）", stage: .ambienceSend, tier: .expert, unit: " Hz", minValue: 500, maxValue: 8000, plainEffect: "Side 四段增益的第二段分频频率（离线为零相位 Butterworth 幅值平方响应）。", interaction: "草稿各自夹范围，DSP 内部强制至少比低频分界高 100 Hz。", keywords: "分频 M/S sideMid"),
        .init(key: "hfSoftenFcHz", title: "高频分界", technical: "hfSoftenFcHz（1000–18000 Hz）", stage: .ambienceSend, tier: .expert, unit: " Hz", minValue: 1000, maxValue: 18000, plainEffect: "Side 高中频与高频段的分界频率，配合高频 Side 增益柔化或拉宽极高频。", interaction: "DSP 实际分界至少比低中频分界高 500 Hz。", keywords: "高频分界 hf soften"),
        .init(key: "sideLowGainDb", title: "低频 Side 增益", technical: "sideLowGainDb（−18…+6 dB）", stage: .ambienceSend, tier: .expert, unit: " dB", minValue: -18, maxValue: 6, plainEffect: "非低频单声道模式下低频 Side 的独立电平。", keywords: "低频 side 增益"),
        .init(key: "sideMidGainDb", title: "低中频 Side 增益", technical: "sideMidGainDb", stage: .ambienceSend, tier: .advanced, unit: " dB", minValue: -18, maxValue: 6, plainEffect: "调整 M/S 低中频段的宽度能量。", keywords: "side 增益"),
        .init(key: "sideUpperMidGainDb", title: "高中频 Side 增益", technical: "sideUpperMidGainDb", stage: .ambienceSend, tier: .advanced, unit: " dB", minValue: -18, maxValue: 6, plainEffect: "调整 M/S 高中频段的宽度与空气感。", keywords: "side 增益"),
        .init(key: "sideHighGainDb", title: "高频 Side 增益", technical: "sideHighGainDb", stage: .ambienceSend, tier: .advanced, unit: " dB", minValue: -18, maxValue: 6, plainEffect: "调整 M/S 高频段的展宽；负值收敛刺耳高频串扰，正值增强高频宽度。", keywords: "高频 side 柔化"),
        .init(key: "naturalCrossfeedDb", title: "串音馈送电平", technical: "naturalCrossfeedDb（−30…0 dB）", stage: .ambienceSend, tier: .advanced, unit: " dB", minValue: -30, maxValue: 0, plainEffect: "独立 Crossfeed 把对侧信号衰减后混入本侧的强度，缓解硬偏左/右乐器的耳机贴耳感。", keywords: "crossfeed 串音 对侧 馈送"),
        .init(key: "naturalDelayMs", title: "串音延迟", technical: "naturalDelayMs（ms）", stage: .ambienceSend, tier: .advanced, unit: " ms", minValue: 0, maxValue: 1.2, plainEffect: "模拟声音绕到头另一侧的自然时间差（典型 0.25–0.35 ms）。", keywords: "crossfeed 延迟 delay ITD"),
        .init(key: "naturalCutoffHz", title: "串音低通频率", technical: "naturalCutoffHz（Hz）", stage: .ambienceSend, tier: .advanced, unit: " Hz", minValue: 500, maxValue: 8000, plainEffect: "只有低于此频率的对侧信号混入；物理上模拟头部对高频的遮挡。", keywords: "crossfeed 低通 cutoff"),

        .init(key: "roomEnabledAcrossLayouts", title: "启用房间声学", technical: "roomEnabledAcrossLayouts 统一房间开关", stage: .roomAcoustics, tier: .simple, plainEffect: "为前方声源添加房间反射或混响尾音，帮助声音离开耳朵平面（外部化），过量则会糊掉结像。", interaction: "跨布局共享的房间偏好（本地写入 roomPreference/erEnabled/adaptiveRoom 三键，便携预设合并为 erEnabled/adaptiveRoom）。", keywords: "房间 混响 反射 开关 room reverb"),
        .init(key: "next.room", title: "房间引擎", technical: "RoomEngine", stage: .roomAcoustics, tier: .advanced, plainEffect: "Jacket 内嵌 ER+LR（随声源过 HRTF）、镜像+Apple Reverb、分频镜像+独立晚场（可带八向 FDN）或纯 Apple Reverb。", interaction: "镜像类房间仅虚拟双音箱/自适应可用；在 M/S 等布局下自动回退 Apple Reverb（保留原偏好）。", keywords: "房间引擎 calibrated rays Apple Jacket 镜像"),
        .init(key: "erPreset", title: "房间尺度 / 预设", technical: "erPreset → roomScale / Apple 预设", stage: .roomAcoustics, tier: .simple, plainEffect: "房间大小尺度（小房间到大教堂六档尺度），同时缩放 Jacket 反射延迟与混响时间或映射 Apple 工厂混响。", keywords: "房间大小 厅堂 小房间 mediumRoom"),
        .init(key: "sideReverbBlend", title: "房间发送量", technical: "sideReverbBlend（0–1）", stage: .roomAcoustics, tier: .simple, minValue: 0, maxValue: 1, plainEffect: "侧向声源送入房间湿声的比例；在分频镜像中同时控制早反射发送。", keywords: "混响发送 reverb blend 湿度"),
        .init(key: "centerReverbBlend", title: "Mid 房间发送", technical: "centerReverbBlend", stage: .roomAcoustics, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "M/S 模式下 Mid 总线的房间发送量（非 M/S 布局不读此项）。", keywords: "中置房间 centerReverb"),
        .init(key: "earlyLevelDb", title: "早反射电平", technical: "earlyLevelDb（dB）", stage: .roomAcoustics, tier: .advanced, unit: " dB", minValue: -60, maxValue: 0, plainEffect: "早期墙面反射相对直达声的电平。适量早反射能建立房间大小与外化线索，太响会产生回声感。", keywords: "早反射 早期反射 ER early"),
        .init(key: "earlyDelayMs", title: "首组反射延迟", technical: "earlyDelayMs（ms，Jacket 引擎）", stage: .roomAcoustics, tier: .expert, unit: " ms", minValue: 5, maxValue: 60, plainEffect: "Jacket 内嵌早反射的基础延迟，乘房间尺度后确定三组 tap 位置。", keywords: "反射延迟 predelay"),
        .init(key: "lateLevelDb", title: "晚混响 / Apple Reverb 电平", technical: "lateLevelDb（dB）", stage: .roomAcoustics, tier: .advanced, unit: " dB", minValue: -60, maxValue: 0, plainEffect: "晚场扩散尾音或 Apple 工厂混响的整体电平。决定余韵丰满度，也最容易降低透明度的旋钮之一。", keywords: "晚混响 尾音 reverb 电平 late"),
        .init(key: "lateRt60Seconds", title: "基础混响时间 RT60", technical: "lateRt60Seconds × roomScale", stage: .roomAcoustics, tier: .advanced, unit: " s", minValue: 0.1, maxValue: 4, plainEffect: "Jacket/分频镜像晚混响衰减 60 dB 的设计时间基数（再乘房间尺度）。", keywords: "RT60 混响时间 衰减"),
        .init(key: "lateDampingHz", title: "晚混响高频阻尼", technical: "lateDampingHz（Hz）", stage: .roomAcoustics, tier: .expert, unit: " Hz", minValue: 800, maxValue: 16000, plainEffect: "混响尾音的高频吸收截止频率；越低尾音越暗越柔和。", keywords: "阻尼 damping 高频吸收"),
        .init(key: "next.lateEnabled", title: "晚混响开关", technical: "next.lateEnabled（JSON 反相存 noTail）", stage: .roomAcoustics, tier: .advanced, plainEffect: "在 Jacket 引擎下只关晚场保留早反射；在 Apple/镜像引擎下开关整个 Apple Reverb；在分频镜像下开关独立晚场。", keywords: "晚混响开关 noTail Apple Reverb 启用"),
        .init(key: "next.fdnEnabled", title: "八向 FDN 晚混响", technical: "fdnEnabled DiffuseFDN", stage: .roomAcoustics, tier: .expert, plainEffect: "把晚场送入 8 个环绕方位的点声源做八声道反馈延迟网络，提升晚场包围方向均匀度。", interaction: "仅分频镜像房间开启且晚混响开启时生效。", keywords: "FDN 八向 反馈延迟 晚场"),
        .init(key: "next.jointRoomBudget", title: "早晚混响联动预算", technical: "jointRoomBudget（linkedWet）", stage: .roomAcoustics, tier: .expert, plainEffect: "把早反射与晚混响的非相干总功率限制在 −9 dB 预算内，防止开镜像后整体变浑。", keywords: "联动预算 湿声 linkedWet"),
        .init(key: "next.lateSendBudgetEnabled", title: "中低频晚混响避让", technical: "lateSendBudget 120–800 Hz", stage: .roomAcoustics, tier: .expert, plainEffect: "削减送入晚场的 120–800 Hz 成分（最多 30%），减少人声与低频被尾音掩盖。", keywords: "晚混响避让 中低频 budget"),
        .init(key: "next.extraReflections", title: "二阶反射", technical: "extraReflections（secondOrder）", stage: .roomAcoustics, tier: .expert, plainEffect: "在六条一阶墙面镜像之外再补两条二阶反射路径，丰富早期反射密度。", keywords: "二阶反射 secondOrder"),
        .init(key: "next.staggeredReflections", title: "微时差错位", technical: "staggeredReflections（timingOffset）", stage: .roomAcoustics, tier: .expert, plainEffect: "给左右侧墙首反射加约 ±0.23/±0.37 ms 的微小不对称时差，降低镜像对称带来的金属染色（不动中置）。", keywords: "微时差 staggered 错位"),
        .init(key: "transientProtection", title: "房间湿声瞬态抑制", technical: "transientProtection（Jacket 内嵌 State 路径）", stage: .roomAcoustics, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "只抑制进入 Jacket 延迟网络的瞬态激励，不改动干声本身。注意分频镜像独立晚场 LateField 不走此门控。", keywords: "房间瞬态 transient"),

        .init(key: "next.backend", title: "双耳渲染后端", technical: "SpatialBackend HRTF HQ / PHASE（Apple Auto 已并入 HRTF HQ）", stage: .binauralRender, tier: .simple, plainEffect: "HRTF HQ 强制高保真头相关传递函数双耳渲染；PHASE 使用 Apple 独立空间引擎。实测 Mac 耳机输出下 Apple Auto（.auto）与 HRTF HQ 逐样本完全相同（maxAbsDiff=0），已从可选列表合并去除。", interaction: "非虚拟双音箱/自适应布局强制显示 HRTF HQ（偏好保留）；PHASE 不支持离线导出与后级 Apple 限幅；旧预设中的 Apple Auto 仍可解码且输出不变。", keywords: "渲染器 后端 HRTF PHASE Apple Auto 双耳"),
        .init(key: "customHRIR", title: "自定义 HRIR / BRIR / HpTF", technical: "会话内参考卷积数据集", stage: .binauralRender, tier: .advanced, plainEffect: "载入自己的 HRIR/SOFA 桥接 JSON、实测音箱 BRIR 和耳机 HpTF 补偿曲线，直接替代 Apple 渲染图做静态卷积。", interaction: "全替代后端：跳过 P/A、M/S、房间、距离衰减与静态空间余量；要求固定正前、房间关、非 PHASE、采样率一致、本地曲目 ≤10 分钟。", keywords: "SOFA HRIR BRIR HpTF 耳机补偿 自定义"),
        .init(key: "outputLimiter", title: "双耳后级限幅", technical: "outputLimiter Apple Peak Limiter / 自定义联动限幅", stage: .spatialOutput, tier: .advanced, plainEffect: "在双耳渲染之后插入动态峰值限制。PHASE 不支持；Crossfeed 不挂；自定义 HRIR 使用 ceilingDb 阈值。", keywords: "限幅 limiter 防爆音 后级"),
        .init(key: "spatialHeadroom", title: "空间静态余量", technical: "SpatialHeadroom 保守峰值求和衰减", stage: .spatialOutput, tier: .expert, plainEffect: "由前级峰值余量自动触发的静态标量：把各空间总线峰值直接相加并预留 6 dB 余量（Crossfeed 不预留 6 dB），乘在环境节点输出音量上。", interaction: "只会衰减不会提升；位于 HRTF 之前，属于保守估计而非最终输出硬保证；与峰值余量共用开关。", keywords: "空间余量 headroom 静态余量", isGlobalDSP: true),

        .init(key: "listeningPose", title: "听者姿态模式", technical: "固定正前 / 自动追踪 / 手动测试", stage: .headTracking, tier: .simple, plainEffect: "固定正前保持声场不随头动；自动追踪用摄像头或耳机传感器保持前方声源稳定在房间原位；手动测试用于离线检查转头效果。", keywords: "头动 追踪 固定 手动 姿态 head tracking"),
        .init(key: "trackerSource", title: "姿态来源", technical: "SpatialTrackerSource", stage: .headTracking, tier: .advanced, plainEffect: "摄像头 Vision 人脸、AirPods 运动传感器或 Apple 系统托管头追。", interaction: "Apple 系统头追需 entitlement com.apple.developer.coremotion.head-pose，否则回退固定正前。", keywords: "摄像头 AirPods 传感器 来源 system"),
        .init(key: "trackingEnabled", title: "自动头动追踪开关", technical: "trackingEnabled", stage: .headTracking, tier: .advanced, plainEffect: "开启自动头动追踪（与手动偏航互斥，Crossfeed 不响应）。开启时会阻止自定义静态 HRIR。", keywords: "头追 开关 tracking"),
        .init(key: "manualYawEnabled", title: "手动偏航测试", technical: "manualYawEnabled", stage: .headTracking, tier: .advanced, plainEffect: "开启后固定听者为指定偏航角，用于检查声场是否稳定在世界坐标。离线 WAV 导出会保留这个固定偏航。", keywords: "手动 yaw 偏航 测试"),
        .init(key: "manualYawDeg", title: "手动偏航角", technical: "manualYawDeg（±180°）", stage: .headTracking, tier: .advanced, unit: "°", minValue: -180, maxValue: 180, plainEffect: "正数表示听者向右转头；此时世界 +30° 声源的相对方位变为 (30 − yaw)。", keywords: "偏航角 yaw 转头角度"),
        .init(key: "sensitivity", title: "偏航灵敏度", technical: "sensitivity（0.2–3）", stage: .headTracking, tier: .expert, minValue: 0.2, maxValue: 3, plainEffect: "非系统追踪源下转头角度增益倍数；大于 1 转一点动更多，小于 1 动作更迟钝。", keywords: "灵敏度 sensitivity"),
        .init(key: "maxYawDeg", title: "最大追踪角限位", technical: "maxYawDeg（5–120°）", stage: .headTracking, tier: .advanced, unit: "°", minValue: 5, maxValue: 120, plainEffect: "限制偏航最大幅度，防止长时间转头累积漂移或角度越界。", keywords: "最大角度 限位 maxYaw"),
        .init(key: "smoothing", title: "渲染器跟随速度", technical: "smoothing（0–1）", stage: .headTracking, tier: .expert, minValue: 0, maxValue: 1, plainEffect: "渲染器 listener 平滑系数：0 完全冻结姿态，1 直接跟随目标（仍会受前面 One-Euro 滤波影响）。", keywords: "平滑 smoothing 跟随"),
        .init(key: "next.predictionMS", title: "短时偏航预测", technical: "predictionMS（0–45 ms）", stage: .headTracking, tier: .advanced, unit: " ms", minValue: 0, maxValue: 45, plainEffect: "用角速度外推补偿滤波延迟、传感器帧龄与音频呈现延迟，减少快速转头时的声像拖尾。内部最多偏移 ±5°。", keywords: "预测 延迟补偿 prediction latency"),
        .init(key: "next.translation", title: "头部平移估算", technical: "next.translation（实验）", stage: .headTracking, tier: .expert, plainEffect: "摄像头模式下根据脸框位置估算头部左右/上下/前后微小平移并写入 listenerPosition。", keywords: "平移 translation 视差"),
        .init(key: "oneEuroMinCutoff", title: "One-Euro 最小截止频率", technical: "oneEuroMinCutoff（Hz）", stage: .headTracking, tier: .expert, unit: " Hz", minValue: 0.05, maxValue: 10, plainEffect: "静止时滤波强度：越小越稳越抗抖，但慢速运动跟随更慢。", keywords: "One-Euro 滤波 抖动 mincutoff"),
        .init(key: "oneEuroBeta", title: "One-Euro 速度系数", technical: "oneEuroBeta", stage: .headTracking, tier: .expert, minValue: 0, maxValue: 2, plainEffect: "运动越快滤波截止频率抬升越多，用于兼顾静止防抖与快转低延迟。", keywords: "One-Euro beta"),
        .init(key: "oneEuroDerivativeCutoff", title: "One-Euro 导数截止", technical: "oneEuroDerivativeCutoff（Hz）", stage: .headTracking, tier: .expert, unit: " Hz", minValue: 0.05, maxValue: 10, plainEffect: "速度估计通道自身的平滑带宽。", keywords: "One-Euro derivative"),
        .init(key: "pitchSign", title: "俯仰方向符号", technical: "pitchSign（±1）", stage: .headTracking, tier: .expert, minValue: -1, maxValue: 1, plainEffect: "翻转俯仰姿态方向映射（±45° 内限幅）。", keywords: "pitch 俯仰 翻转"),
        .init(key: "rollSign", title: "侧倾方向符号", technical: "rollSign（±1）", stage: .headTracking, tier: .expert, minValue: -1, maxValue: 1, plainEffect: "翻转头部侧倾（roll）方向映射。", keywords: "roll 侧倾 翻转"),
        .init(key: "experiments.softYawLimit", title: "软角度限位", technical: "softYawLimit", stage: .headTracking, tier: .expert, plainEffect: "在 0.7 倍限位角之后平滑指数趋近最大角，避免到限位时突然撞墙产生粘滞感。", keywords: "软限位 soft yaw"),
        .init(key: "yawOverride", title: "本机偏航方向校准", technical: "cameraYawOverride / motionYawOverride", stage: .headTracking, tier: .expert, plainEffect: "按追踪来源记忆左右转向符号（±1）。属于本机校准，导出预设时自动剔除，应用预设时保留本机当前值。", keywords: "方向反了 左右反 校准 yawSign override")
    ]

    public static func descriptor(for key: String) -> SpatialParameterDescriptor? {
        parameterCatalog.first { $0.key == key }
    }

    public static func inspect(
        settings s: SpatialSettings,
        peakProtection: Bool = true,
        normalization: Bool = false,
        ceilingDb: Double = -1.0,
        upsampling: Bool = true,
        factor: Int = 2,
        srcMode: SRCMode = .jacket,
        customBinauralActive: Bool = false,
        liveInput: Bool = false
    ) -> [SpatialDspStageReport] {
        let cfg = SpatialPrepConfig(settings: s)
        let hasPA = s.hasPA
        let model = s.hasModel
        let phase = s.usesPhase
        let be = s.effectiveBackend
        var reports: [SpatialDspStageReport] = []

        // L0 Decode / master bypass
        var l0Reasons: [String: String] = [:]
        var l0Warn: [String] = []
        let l0State: SpatialDspStageState
        let l0Summary: String
        if !s.enabled {
            l0State = .bypassed
            l0Summary = "空间音频已关闭：本地输出解码立体声，外部输入按干声直通。"
        } else if customBinauralActive {
            l0State = .fallback
            l0Summary = "自定义参考卷积已接管输出：空间预处理层被整体替代（仅保留升频/向下归一）"
        } else {
            l0State = .active
            l0Summary = "\(s.layout.title) · \(s.signalPath)"
        }
        if s.layout.isLegacy { l0Warn.append("当前为旧版兼容布局，保存后会按兼容规则归一。") }
        if !s.enabled { l0Reasons["layout"] = "空间音频总开关已关闭；开启后此方案生效。" }
        reports.append(SpatialDspStageReport(stageID: .decode, state: l0State, summary: l0Summary, flow: "音源 PCM → 双声道 Float 流", warnings: l0Warn, inactiveReasons: l0Reasons))

        // L1 SRC
        let effectiveFactor = cfgEffectiveFactor(requested: factor, specDefaultNote: false)
        var l1Reasons: [String: String] = [:]
        if !upsampling { l1Reasons["converter"] = "升频开关已关闭，保持源采样率。"; l1Reasons["factor"] = "升频开关已关闭。"; l1Reasons["designSpec"] = "升频开关已关闭。" }
        if srcMode != .jacket && upsampling { l1Reasons["designSpec"] = "当前使用 Apple SRC，滤波器规格只对 Jacket FIR 生效。" }
        if factor == 4 { l1Reasons["factor"] = upsampling ? "" : l1Reasons["factor"] ?? "" }
        if factor == 4, l1Reasons["factor"] == "" { l1Reasons.removeValue(forKey: "factor") }
        let l1State: SpatialDspStageState = !upsampling ? .bypassed : (srcMode == .jacket ? .active : .partial)
        let l1Summary: String
        if !upsampling { l1Summary = "保持源采样率，不做升频" + (phase ? "（PHASE 仍需对齐系统默认设备时钟）" : "。") }
        else if srcMode == .jacket { l1Summary = "Jacket Float64 多相 FIR · 目标 \(effectiveFactor)× 家族采样率（44.1→88.2、48→96 kHz）" }
        else { l1Summary = "\(srcMode.title) · 系统 AVAudioConverter 转换" }
        var l1Warn: [String] = []
        if phase { l1Warn.append("PHASE 输出采样率固定为系统默认输出设备当前采样率；开启升频或源率不同都会先转换到该速率。") }
        if liveInput { l1Warn.append("实时外部输入不做整曲 FIR 升频，仅做 ±3000 ppm 时钟伺服 ASRC。") }
        reports.append(SpatialDspStageReport(stageID: .upsampling, state: liveInput ? .bypassed : l1State, summary: liveInput ? "外部输入时钟伺服 ASRC（非整曲 FIR 升频）" : l1Summary, flow: "解码 PCM → 目标采样率 Float32", warnings: l1Warn, inactiveReasons: l1Reasons, liveSupported: false))

        // L2 Static level
        var l2Reasons: [String: String] = [:]
        if !peakProtection { l2Reasons["ceilingDb"] = customBinauralActive ? "自定义路径开启限幅时才用 ceilingDb。" : "峰值余量已关闭，ceilingDb 仅作用于自定义 HRIR 限幅（若开启）。" }
        l2Reasons["spatialHeadroom"] = peakProtection ? "" : "整曲峰值余量关闭时不计算空间静态余量。"
        if l2Reasons["spatialHeadroom"] == "" { l2Reasons.removeValue(forKey: "spatialHeadroom") }
        let l2State: SpatialDspStageState = peakProtection || normalization ? .active : .bypassed
        var l2Parts: [String] = []
        if peakProtection { l2Parts.append(String(format: "真峰超 %.1f dBTP 时静态衰减", ceilingDb)) }
        if normalization { l2Parts.append("向下响度归一（不提升安静曲目）") }
        if l2Parts.isEmpty { l2Parts.append("干声直通电平，无前级衰减") }
        reports.append(SpatialDspStageReport(stageID: .staticLevel, state: l2State, summary: l2Parts.joined(separator: " · "), flow: "SRC 后 Float64 → 静态增益 → Float32 立体声", inactiveReasons: l2Reasons))

        // L3 P/A decomposition
        let paStage = makePAAStage(s: s, cfg: cfg, hasPA: hasPA, model: model, phase: phase, liveInput: liveInput, customBinauralActive: customBinauralActive)
        reports.append(paStage)

        // L4 Refinement & guidance
        var l4Reasons: [String: String] = [:]
        var l4Warn: [String] = []
        if liveInput || customBinauralActive || !model || phase {
            let why = liveInput ? "实时外部输入不使用整曲精修。" : (customBinauralActive ? "自定义参考卷积已替代空间前级。" : (phase ? "PHASE 下精修不在标准 Apple 图路径。" : (s.layout != .adaptive || !s.enabled ? "非自适应空间方案不执行 P/A 精修。" : "总环境发送为 0 或非协方差算法，基础分解未运行或无需精修。")))
            for k in ["next.refinement", "next.sustainProtectionEnabled", "next.multiResolution", "next.confidenceProtectionEnabled", "directionalFocus", "next.understand", "experiments.stateSpacePrior", "experiments.refineContinuity", "streamingAnalysis"] {
                l4Reasons[k] = why
            }
        } else {
            if cfg.refinement != .off {
                if cfg.protectSustains {
                    l4Reasons["next.sustainProtectionEnabled"] = ""
                } else {
                    l4Reasons["next.sustainProtectionEnabled"] = cfg.refinement.usesWPE ? "持续音保护开关未勾选（WPE 已开启，但未启用持续音保护）。" : "持续音保护只在开启 WPE 去混响时生效。"
                }
            } else {
                l4Reasons["next.sustainProtectionEnabled"] = "未开启 WPE 去混响。"
                l4Reasons["directionalFocus"] = s.effectiveModelVersion == SpatialModelVersion.legacy ? "未开精修时方向聚焦由基础层处理（v1 下仍可生效）。" : "实验模型只在精修开启时使用方向聚焦。"
            }
            if l4Reasons["next.sustainProtectionEnabled"] == "" { l4Reasons.removeValue(forKey: "next.sustainProtectionEnabled") }
            if !cfg.refine { l4Reasons.removeValue(forKey: "directionalFocus") }
            if cfg.directionalFocus == 0 && s.directionalFocus > 0 { l4Reasons["directionalFocus"] = "声像保真较高（1 − p² 缩放后趋近 0）或未满足模型条件。" }
            if s.primaryImagePreservation >= 1 { l4Reasons["directionalFocus"] = "声像保真 = 1 时方向聚焦被强制清零。" }
            l4Reasons["next.multiResolution"] = cfg.multiResolution ? "" : "仅 v1 协方差模型支持多分辨率；当前为 \(SpatialModelVersion.title(cfg.modelVersion))。"
            l4Reasons["next.confidenceProtectionEnabled"] = cfg.confidenceProtection ? "" : "仅 v1 协方差模型支持主声置信保护。"
            l4Reasons["next.understand"] = cfg.understand ? "" : (AppleCapabilities.music ? "乐器辅助开关未打开。" : "当前系统或构建不支持 Music Understanding（需 macOS 27 及对应 SDK）。")
            l4Reasons["experiments.stateSpacePrior"] = cfg.stateSpacePrior ? "" : "状态空间先验未开启。"
            l4Reasons["experiments.refineContinuity"] = cfg.refineContinuity ? "" : "跨窗连续性开关未开启。"
            if cfg.refineContinuity && !cfg.streaming {
                l4Warn.append("未开流式分块时，跨窗连续仅作用于精修字典空间先验；分块环境先验权重 crossWindowPriorBlend 只在 streamingAnalysis 开启的分块准备路径读取。")
            }
            l4Reasons["streamingAnalysis"] = cfg.streaming ? "" : (s.streamingAnalysis ? "PHASE 或非模型路径禁用流式分块。" : "流式分块开关未开启。")
            if cfg.refinement == .nmf && s.next.sustainProtectionEnabled { l4Warn.append("持续音保护只在开启 WPE 时生效，当前 NMF 单级不会触发。") }
        }
        let l4Active = cfg.refinement != .off || cfg.understand || cfg.stateSpacePrior || cfg.multiResolution || cfg.confidenceProtection || cfg.refineContinuity
        reports.append(SpatialDspStageReport(stageID: .paRefinement, state: l4Reasons.count == 9 ? .bypassed : (l4Active ? .active : .bypassed), summary: makeRefineSummary(s: s, cfg: cfg, hasPA: hasPA && !customBinauralActive && !liveInput), flow: "残差 y → 可选 NMF/EM、WPE、乐器引导 → 再路由", warnings: l4Warn, inactiveReasons: l4Reasons, liveSupported: false))

        // L5 Ambience send / diffusion / MS bands
        var l5Reasons: [String: String] = [:]
        var l5Warn: [String] = []
        let amb = cfg.ambient
        if s.layout == .adaptive && !customBinauralActive {
            l5Reasons["naturalCrossfeedDb"] = "仅 Crossfeed 布局使用串音参数。"; l5Reasons["naturalDelayMs"] = "仅 Crossfeed 布局使用串音参数。"; l5Reasons["naturalCutoffHz"] = "仅 Crossfeed 布局使用串音参数。"
            l5Reasons["bassMonoEnabled"] = "低频单声道属于 M/S 三路参数。"; l5Reasons["bassMonoHz"] = "低频单声道属于 M/S 三路参数。"
            if !hasPA {
                for k in ["effectiveMidSend", "effectiveSideSend", "next.midSend", "next.sideSend", "next.covarianceStrength", "next.directionalSendCovarianceEnabled"] {
                    l5Reasons[k] = "总环境发送量为 0，P/A 已旁路，环境总线静音。"
                }
            } else {
                l5Reasons["next.midSend"] = "请使用简洁/进阶视图的「共同成分送入环境比例」直接编辑有效值。"
                l5Reasons["next.sideSend"] = "请使用「差异成分送入环境比例」直接编辑有效值。"
            }
            l5Reasons["next.ambient"] = phase ? "PHASE 强制使用独立侧后方点声源。" : (liveInput && amb != s.next.ambient ? "实时输入使用自身环境路由。" : "")
            if l5Reasons["next.ambient"] == "" { l5Reasons.removeValue(forKey: "next.ambient") }
            l5Reasons["next.ambientAngle"] = (amb == .bed || amb == .quad) ? "环境床在环境节点内播放，不摆放侧后点声源。" : ""
            if l5Reasons["next.ambientAngle"] == "" { l5Reasons.removeValue(forKey: "next.ambientAngle") }
            if amb == .multiband {
                l5Reasons["next.diffusionAmount"] = ""
                l5Reasons["next.diffusionAdaptive"] = s.next.diffusionAmount > 0 ? "" : "扩散强度为 0，自适应扩散随扩散器一起旁路。"
                l5Reasons["next.diffusionLowMid"] = s.next.diffusionAmount > 0 ? "" : "扩散强度为 0，不读取中低频扩散。"
                l5Reasons["next.diffusionTransient"] = (s.next.diffusionAmount > 0 && s.next.diffusionAdaptive) ? "" : "需要扩散强度 > 0 且开启自适应扩散。"
            } else if amb == .diffuse && cfg.parametricScene {
                for k in ["next.diffusionAmount", "next.diffusionAdaptive", "next.diffusionLowMid", "next.diffusionTransient"] { l5Reasons[k] = "只有「扩散强度」用于四向扩散的目标相干度旋转。" }
                l5Reasons.removeValue(forKey: "next.diffusionAmount")
            } else {
                for k in ["next.diffusionAmount", "next.diffusionAdaptive", "next.diffusionLowMid", "next.diffusionTransient"] { l5Reasons[k] = "当前环境形态不使用分频扩散参数。" }
            }
            l5Reasons["next.covarianceStrength"] = makeCovarianceInactiveReason(s: s, cfg: cfg, sendStage: false)
            l5Reasons["next.directionalSendCovarianceEnabled"] = s.canUseDirectionalSendCovariance ? "" : "需分频扩散、扩散量 > 0 且声像保真 < 1。"
            if l5Reasons["next.covarianceStrength"] == "" { l5Reasons.removeValue(forKey: "next.covarianceStrength") }
            if l5Reasons["next.directionalSendCovarianceEnabled"] == "" { l5Reasons.removeValue(forKey: "next.directionalSendCovarianceEnabled") }
            l5Reasons["experiments.parametricScene"] = s.canUseParametricScene ? "" : "只在四向全通扩散路由生效（P/A 激活且非 PHASE）；单独五方向前方已停用（实测拉低保真约 3–4 分），分频扩散/环境床/点声源不使用此开关。"
            if s.canUseParametricScene && !s.experiments.parametricScene { l5Reasons["experiments.parametricScene"] = "" }
            if l5Reasons["experiments.parametricScene"] == "" { l5Reasons.removeValue(forKey: "experiments.parametricScene") }
            if s.effectiveAmbientMidSend == 0 && s.effectiveAmbientSideSend == 0 && hasPA {
                l5Warn.append("Mid 与 Side 有效发送同时为 0：分解仍在运行，但环境总线完全静音，全部成分留在前方。")
            }
            if s.primaryImagePreservation >= 1, s.next.covarianceStrength > 0 {
                l5Warn.append("声像保真为 1，目标协方差去相关已被强制清零（存储值仍保留）。")
            }
        } else {
            for k in ["effectiveMidSend", "effectiveSideSend", "next.midSend", "next.sideSend", "next.ambient", "next.ambientAngle", "next.diffusionAmount", "next.diffusionAdaptive", "next.diffusionLowMid", "next.diffusionTransient", "next.covarianceStrength", "next.directionalSendCovarianceEnabled", "experiments.parametricScene"] {
                l5Reasons[k] = s.layout == .crossfeed ? "独立 Crossfeed 不走 P/A 环境总线。" : "当前方案不使用自适应 P/A 环境发送总线。"
            }
            l5Reasons["bassMonoEnabled"] = s.layout == .msThree ? "" : "仅 M/S 三路布局使用低频单声道。"
            l5Reasons["bassMonoHz"] = s.layout == .msThree ? "" : "仅 M/S 三路布局使用分频点。"
            if l5Reasons["bassMonoEnabled"] == "" { l5Reasons.removeValue(forKey: "bassMonoEnabled") }
            if l5Reasons["bassMonoHz"] == "" { l5Reasons.removeValue(forKey: "bassMonoHz") }
            for k in ["centerReverbBlend"] { _ = k }
            l5Reasons["sideLowGainDb"] = (s.layout == .msThree && !s.bassMonoEnabled) ? "" : "需 M/S 布局且关闭「低频单声道化」。"
            if l5Reasons["sideLowGainDb"] == "" { l5Reasons.removeValue(forKey: "sideLowGainDb") }
            for k in ["sideMidCrossoverHz", "hfSoftenFcHz", "sideMidGainDb", "sideUpperMidGainDb", "sideHighGainDb", "sideGain"] {
                l5Reasons[k] = s.layout == .msThree ? "" : "仅 M/S 三路布局使用 Side 分频参数。"
                if l5Reasons[k] == "" { l5Reasons.removeValue(forKey: k) }
            }
            l5Reasons["centerGain"] = s.layout == .msThree ? "" : "仅 M/S 三路布局使用 Mid 总电平。"
            if l5Reasons["centerGain"] == "" { l5Reasons.removeValue(forKey: "centerGain") }
            if s.layout.usesCrossfeed {
                for k in ["naturalCrossfeedDb", "naturalDelayMs", "naturalCutoffHz"] { l5Reasons[k] = "" }
                l5Reasons["naturalCrossfeedDb"] = nil; l5Reasons["naturalDelayMs"] = nil; l5Reasons["naturalCutoffHz"] = nil
            } else {
                for k in ["naturalCrossfeedDb", "naturalDelayMs", "naturalCutoffHz"] { l5Reasons[k] = "仅 Crossfeed 或旧自然音箱布局使用串音参数。" }
            }
        }
        let l5Summary: String
        if s.layout == .msThree {
            l5Summary = "M/S 四段互补分频 · 实际分界 \(fmtHz(cfg.bassMonoHz)) / \(fmtHz(cfg.sideMidCrossoverHz)) / \(fmtHz(cfg.hfSoftenFcHz)) Hz · Side 总增益 \(String(format: "%.2f", cfg.sideGain))"
        } else if s.layout.usesCrossfeed {
            l5Summary = String(format: "Crossfeed %.1f dB · 延迟 %.2f ms · 低通 %.0f Hz（无 HRTF / 无房间）", cfg.naturalCrossfeedDb, cfg.naturalDelayMs, cfg.naturalCutoffHz)
        } else if s.layout == .adaptive {
            l5Summary = hasPA ? "\(s.ambientLabel) · 有效 Mid 发送 \(pct(s.effectiveAmbientMidSend)) / Side 发送 \(pct(s.effectiveAmbientSideSend)) · 环境方位 \(s.ambientAzimuths.map { String(format: "%.0f°", $0) }.joined(separator: ", "))" : "P/A 已旁路 · 环境总线静音"
        } else {
            l5Summary = "立体声直接送环境床/点声源，不做 P/A 环境提取"
        }
        reports.append(SpatialDspStageReport(stageID: .ambienceSend, state: hasPA || s.layout.usesCrossfeed || s.layout == .msThree ? .active : .partial, summary: l5Summary, flow: "残差或立体声 → 环境路由/扩散 → 环境点或环境床", warnings: l5Warn, inactiveReasons: l5Reasons))

        // L6 Front allocation & geometry
        var l6Reasons: [String: String] = [:]
        if s.layout == .adaptive && model && !phase {
            l6Reasons["next.fiveDirections"] = ""
            l6Reasons["next.independentCenter"] = ""
            if !s.next.fiveDirections { l6Reasons["next.fiveDirections"] = "当前前方布局不是五方向。" }
            l6Reasons["next.independentCenter"] = s.usesIndependentCenter ? "" : "需开启 NMF/EM 精修、独立中置开关且中置分配 > 0。"
            l6Reasons["next.centerAllocation"] = s.usesIndependentCenter ? "" : "独立中置当前未生效。"
        } else {
            for k in ["next.fiveDirections", "next.independentCenter", "next.centerAllocation"] {
                l6Reasons[k] = !s.enabled || s.layout != .adaptive ? "仅自适应空间增强的协方差模型可切换五方向/独立中置。" : (phase ? "PHASE 强制前方双总线，不支持五方向/独立中置。" : "需要开启 P/A 并选择协方差模型。")
            }
        }
        for k in ["sideAzimuthDeg", "speakerRadiusMeters", "sideDistanceFactor", "distanceReferenceMeters", "distanceRolloffFactor", "sideElevationMeters"] {
            l6Reasons[k] = s.layout.hasPointSources ? "" : "当前布局没有前方点声源（如环境床/Crossfeed）。"
            if l6Reasons[k] == "" { l6Reasons.removeValue(forKey: k) }
        }
        l6Reasons["centerElevationMeters"] = s.layout == .msThree ? "" : "仅 M/S 三路非独立中置布局使用。"
        l6Reasons["centerDistanceFactor"] = s.layout == .msThree ? "" : "仅 M/S 三路非独立中置布局使用。"
        if l6Reasons["centerElevationMeters"] == "" { l6Reasons.removeValue(forKey: "centerElevationMeters") }
        if l6Reasons["centerDistanceFactor"] == "" { l6Reasons.removeValue(forKey: "centerDistanceFactor") }
        let frontAz = s.frontAzimuths.map { String(format: "%+.0f°", $0) }.joined(separator: " ")
        reports.append(SpatialDspStageReport(stageID: .frontAllocation, state: s.layout.hasPointSources ? .active : .bypassed, summary: s.layout.hasPointSources ? "前方总线 \(frontAz.isEmpty ? "—" : frontAz) · 基准半径 \(String(format: "%.2f", s.speakerRadiusMeters)) m" : "无独立前方点声源总线", flow: "前方 L/R(/C/内层) → 带几何位置的点声源节点", inactiveReasons: l6Reasons))

        // L7 Room acoustics
        var l7Reasons: [String: String] = [:]
        var l7Warn: [String] = []
        let roomOn = s.effectiveRoomEnabled
        let eng = s.effectiveRoomEngine
        l7Reasons["roomEnabledAcrossLayouts"] = s.layout.supportsRoom ? "" : "当前布局不支持人工房间（Crossfeed）。"
        if l7Reasons["roomEnabledAcrossLayouts"] == "" { l7Reasons.removeValue(forKey: "roomEnabledAcrossLayouts") }
        if !roomOn {
            for k in ["next.room", "erPreset", "sideReverbBlend", "centerReverbBlend", "earlyLevelDb", "earlyDelayMs", "lateLevelDb", "lateRt60Seconds", "lateDampingHz", "next.lateEnabled", "next.fdnEnabled", "next.jointRoomBudget", "next.lateSendBudgetEnabled", "next.extraReflections", "next.staggeredReflections", "transientProtection"] {
                l7Reasons[k] = "房间声学总开关已关闭。"
            }
        } else {
            l7Reasons["centerReverbBlend"] = s.layout == .msThree ? "" : "仅 M/S 三路读取中置房间发送。"
            l7Reasons["earlyDelayMs"] = eng == .jacket && !phase ? "" : "首组反射延迟只在 Jacket 内嵌房间引擎读取。"
            l7Reasons["earlyLevelDb"] = (!phase && eng != .apple) ? "" : "纯 Apple Reverb 引擎使用工厂脉冲响应，不单独读取 earlyLevelDb。"
            l7Reasons["lateRt60Seconds"] = ((eng == .jacket || s.usesCalibratedRoom) && (!phase || s.usesPhase)) && eng != .apple ? "" : "RT60 设计基数只在 Jacket 或分频镜像晚场读取。"
            l7Reasons["lateDampingHz"] = eng == .jacket || s.usesCalibratedRoom ? "" : "高频阻尼只在 Jacket/分频镜像晚场网络读取。"
            l7Reasons["transientProtection"] = eng == .jacket && !phase ? "Jacket 内嵌房间读取（分频镜像独立晚场不经过此门控）。" : "只在 Jacket 内嵌房间引擎路径生效。"
            l7Reasons["next.fdnEnabled"] = s.usesCalibratedRoom && s.next.lateEnabled ? "" : "八向 FDN 只在分频镜像房间且晚混响开启时生效。"
            l7Reasons["next.jointRoomBudget"] = s.usesCalibratedRoom ? "" : "联动湿声预算只在分频镜像房间计算。"
            l7Reasons["next.lateSendBudgetEnabled"] = s.usesCalibratedRoom && s.next.lateEnabled ? "" : "中低频避让只作用于分频镜像独立晚场激励。"
            l7Reasons["next.extraReflections"] = s.usesCalibratedRoom ? "" : "二阶反射只在分频镜像房间路径添加。"
            l7Reasons["next.staggeredReflections"] = s.usesCalibratedRoom ? "" : "微时差只作用于分频镜像路径。"
            if !s.next.lateEnabled {
                if eng == .apple || eng == .rays { l7Reasons["lateLevelDb"] = "Apple Reverb 已关闭（next.lateEnabled = false），无湿声输出。" }
                else { l7Reasons["lateLevelDb"] = "晚混响开关已关闭。" }
                l7Reasons["lateRt60Seconds"] = l7Reasons["lateRt60Seconds"] ?? "晚混响已关闭。"
            }
            for k in l7Reasons.keys where l7Reasons[k] == "" { l7Reasons.removeValue(forKey: k) }
            if (s.next.room == .rays || s.next.room == .calibrated) && eng == .apple {
                l7Warn.append("当前布局不支持镜像房间，偏好保留但已回退使用 Apple Reverb。")
            }
            if !s.hasRoomSend && !phase {
                l7Warn.append("房间开关已开启，但当前没有任何湿声发送（发送量为 0 或 Apple Reverb 被关闭）。")
            }
        }
        reports.append(SpatialDspStageReport(stageID: .roomAcoustics, state: !roomOn ? .bypassed : (s.hasRoomSend || phase ? .active : .partial), summary: makeRoomSummary(s: s), flow: "房间湿声（离线烘入总线 / 镜像点源 / Apple 共享混响 / 独立晚场）", warnings: l7Warn, inactiveReasons: l7Reasons))

        // L8 Binaural renderer
        var l8Reasons: [String: String] = [:]
        var l8Warn: [String] = []
        l8Reasons["next.backend"] = ""
        if s.layout != .directStereo && s.layout != .adaptive && s.layout != .crossfeed {
            l8Reasons["next.backend"] = "此布局实际使用 HRTF HQ（偏好已保留，切回兼容布局恢复）。"
            l8Warn.append("当前布局不支持 Apple Auto 偏好直用，实际后端为 \(be.rawValue)。")
        }
        l8Reasons["customHRIR"] = ""
        if customBinauralActive {
            l8SummarySet(&l8Warn, custom: true)
        }
        if phase {
            l8Warn.append("PHASE 使用系统默认输出设备；不支持离线 WAV 导出、后级 Apple Peak Limiter、镜像/独立晚场、五方向/独立中置与流式起播。")
        }
        if l8Reasons["next.backend"] == "" { l8Reasons.removeValue(forKey: "next.backend") }
        let l8State: SpatialDspStageState = !s.enabled || s.layout == .crossfeed ? .bypassed : (customBinauralActive ? .fallback : (phase ? .partial : .active))
        let l8Summary: String = customBinauralActive ? "自定义 HRIR/BRIR 四路静态卷积（固定头位）" : (!s.enabled || s.layout == .crossfeed ? "不经过双耳渲染（立体声直通 / Crossfeed 本侧混合）" : "\(phase ? "PHASE" : be.rawValue) 双耳渲染 · outputType = headphones")
        reports.append(SpatialDspStageReport(stageID: .binauralRender, state: l8State, summary: l8Summary, flow: customBinauralActive ? "干声立体声 → 4 路 FFT 卷积 → L/R" : "所有点声源 / 环境床 / 晚场 → AVAudioEnvironmentNode", warnings: l8Warn, inactiveReasons: l8Reasons))

        // L9 Head tracking
        var l9Reasons: [String: String] = [:]
        var l9Warn: [String] = []
        let poseMode = s.manualYawEnabled ? "手动偏航 \(String(format: "%+.0f°", s.manualYawDeg))" : (s.trackingEnabled ? "自动追踪（\(s.trackerSource.rawValue)）" : "固定正前方")
        if !s.layout.usesHeadTracking {
            for d in parameterCatalog where d.stage == .headTracking { l9Reasons[d.key] = "Crossfeed 布局不响应听者头动。" }
        } else if !s.trackingEnabled || s.manualYawEnabled {
            let why = s.manualYawEnabled ? "手动偏航模式下自动追踪参数不生效。" : "自动追踪已关闭，听者可保持固定正前。"
            for k in ["trackerSource", "sensitivity", "maxYawDeg", "smoothing", "next.predictionMS", "next.translation", "oneEuroMinCutoff", "oneEuroBeta", "oneEuroDerivativeCutoff", "pitchSign", "rollSign", "experiments.softYawLimit", "yawOverride"] {
                l9Reasons[k] = why
            }
            l9Reasons["manualYawDeg"] = s.manualYawEnabled ? "" : "手动偏航模式未开启。"
            if l9Reasons["manualYawDeg"] == "" { l9Reasons.removeValue(forKey: "manualYawDeg") }
            if !s.manualYawEnabled {
                for k in ["manualYawEnabled"] { _ = k }
            }
        } else {
            l9Reasons["manualYawDeg"] = "手动偏航模式下才使用手动偏航角。"
            if s.trackerSource == .system {
                for k in ["sensitivity", "maxYawDeg", "smoothing", "next.predictionMS", "oneEuroMinCutoff", "oneEuroBeta", "oneEuroDerivativeCutoff", "pitchSign", "rollSign", "yawOverride"] {
                    l9Reasons[k] = "Apple 系统托管头追：平滑、限位、预测与校准全部由系统负责。"
                }
            }
            l9Reasons["next.translation"] = s.trackerSource == .visionCamera && s.layout.hasPointSources ? "" : "只有摄像头来源且有点声源时才估算平移。"
            if l9Reasons["next.translation"] == "" { l9Reasons.removeValue(forKey: "next.translation") }
            if !AppleCapabilities.headTracking && s.trackerSource == .system {
                l9Warn.append("当前签名缺少系统头追 entitlement，原生追踪不会激活，将回退固定正前方。")
            }
        }
        l9Reasons["trackingEnabled"] = s.layout.usesHeadTracking ? "" : "Crossfeed 不支持头动。"
        l9Reasons["listeningPose"] = s.layout.usesHeadTracking ? "" : "Crossfeed 不支持头动。"
        l9Reasons["manualYawEnabled"] = s.layout.usesHeadTracking ? "" : "Crossfeed 不支持头动。"
        for k in ["trackingEnabled", "listeningPose", "manualYawEnabled"] where l9Reasons[k] == "" { l9Reasons.removeValue(forKey: k) }
        if l9Reasons["trackingEnabled"] == nil && !s.layout.usesHeadTracking { l9Reasons["trackingEnabled"] = "Crossfeed 不支持头动。" }
        if s.trackingEnabled && s.manualYawEnabled { l9Warn.append("trackingEnabled 与 manualYawEnabled 同时存储为真：代码优先执行手动偏航（UI 互斥保证不会出现此组合）。") }
        reports.append(SpatialDspStageReport(stageID: .headTracking, state: s.layout.usesHeadTracking && (s.trackingEnabled || s.manualYawEnabled) ? .active : (s.layout.usesHeadTracking ? .bypassed : .unavailable), summary: poseMode, flow: "姿态来源 → One-Euro / 限位 / 预测 → listener 姿态（不旋转声源世界坐标）", warnings: l9Warn, inactiveReasons: l9Reasons))

        // L10 Spatial output gain & limiter
        var l10Reasons: [String: String] = [:]
        if !s.outputLimiter || phase || s.layout == .crossfeed { l10Reasons["outputLimiter"] = phase ? "PHASE 不挂载 Apple Peak Limiter。" : (s.layout == .crossfeed ? "Crossfeed 路径不挂后级限幅。" : "后级限幅已关闭。") }
        if l10Reasons["outputLimiter"] == "" { l10Reasons.removeValue(forKey: "outputLimiter") }
        l10Reasons["spatialHeadroom"] = peakProtection && s.enabled && !customBinauralActive ? "" : "需开启「整曲峰值余量」且空间预处理产出总线时计算。"
        if l10Reasons["spatialHeadroom"] == "" { l10Reasons.removeValue(forKey: "spatialHeadroom") }
        var outParts: [String] = []
        outParts.append(peakProtection && s.enabled ? "空间静态余量启用" : "无空间静态余量")
        if s.outputLimiter && !phase { outParts.append(customBinauralActive ? "自定义联动限幅" : "Apple Peak Limiter") } else { outParts.append("无动态限幅") }
        outParts.append("播放音量 \(pct(1.0)) 由硬件/节点控制")
        reports.append(SpatialDspStageReport(stageID: .spatialOutput, state: s.outputLimiter && !phase ? .active : .partial, summary: outParts.joined(separator: " · "), flow: "环境节点输出增益 → (可选限幅) → 主混音器 → 输出 DAC", warnings: [], inactiveReasons: l10Reasons))

        return reports.sorted { lOrder($0.stageID) < lOrder($1.stageID) }
    }

    private static func lOrder(_ id: SpatialDspStageID) -> Int {
        SpatialDspStageID.allCases.firstIndex(of: id) ?? 0
    }

    private static func l8SummarySet(_ w: inout [String], custom: Bool) {
        if custom { w.append("自定义参考卷积生效中：P/A、M/S、房间、镜像、距离衰减与空间余量均被跳过。") }
    }

    private static func cfgEffectiveFactor(requested: Int, specDefaultNote: Bool) -> Int {
        requested == 4 ? 4 : 2
    }

    private static func pct(_ v: Double) -> String { String(format: "%.0f%%", min(max(v, 0), 1) * 100) }
    private static func fmtHz(_ hz: Double) -> String { hz >= 1000 ? String(format: "%.1fk", hz / 1000).replacingOccurrences(of: ".0k", with: "k") : String(format: "%.0f", hz) }

    private static func makePAAStage(s: SpatialSettings, cfg: SpatialPrepConfig, hasPA: Bool, model: Bool, phase: Bool, liveInput: Bool, customBinauralActive: Bool) -> SpatialDspStageReport {
        var reasons: [String: String] = [:]
        var warn: [String] = []
        let paKeys = ["primaryAmbientAlgorithm", "modelVersion", "stabilizeCenter", "primaryImagePreservation", "primaryTransientProtection", "primaryBassProtection", "primaryImbalanceConstraint", "primaryAmbientLearning", "primaryStatisticalShrinkage"]
        let offReason: String = customBinauralActive ? "自定义参考卷积已替代 P/A 分解。" : (s.layout != .adaptive ? "P/A 分解只在自适应空间增强布局运行。" : (!s.enabled ? "空间音频总开关已关闭。" : "总环境发送量为 0，离线 P/A 已旁路（房间仍会作用于干声）。"))
        if !hasPA || customBinauralActive {
            for k in paKeys { reasons[k] = offReason }
            return SpatialDspStageReport(stageID: .paDecomposition, state: .bypassed, summary: customBinauralActive ? "已跳过（自定义卷积替代）" : "P/A 分解未运行（前方保留原始立体声干声）", flow: "立体声 → (未分解) → 前方直传", inactiveReasons: reasons)
        }
        let alg = s.primaryAmbientAlgorithm
        if alg == .classic {
            reasons["primaryTransientProtection"] = "经典 PCA 不读取起音保护滑块。"
            reasons["primaryBassProtection"] = "经典 PCA 不读取低频保护滑块。"
            reasons["primaryImbalanceConstraint"] = "仅稳健 Wiener 读取。"
            for k in ["primaryAmbientLearning", "primaryImagePreservation", "primaryStatisticalShrinkage", "modelVersion"] { reasons[k] = "经典 PCA 不使用协方差模型参数。" }
        } else if alg == .enhanced {
            reasons["modelVersion"] = "稳健 Wiener 不使用版本子模型选择。"
            for k in ["primaryAmbientLearning", "primaryImagePreservation", "primaryStatisticalShrinkage"] { reasons[k] = "稳健 Wiener 不使用协方差 v1 专属参数。" }
        } else {
            reasons["primaryImbalanceConstraint"] = "仅稳健 Wiener 算法使用声道不平衡约束。"
            let mv = s.effectiveModelVersion
            if mv == SpatialModelVersion.paramWiener {
                reasons["primaryImagePreservation"] = s.canAdjustPAImage || s.primaryImagePreservation >= 1 ? "" : "P2 基础掩膜由固定曲线决定；当前只影响后续聚焦/去相关。"
                if s.canAdjustPAImage || s.primaryImagePreservation >= 1 { reasons.removeValue(forKey: "primaryImagePreservation") }
                warn.append("Wiener P2 的基础声像保护曲线固定，拖动声像保真滑块不改变基础分解掩膜。")
            }
            if mv != SpatialModelVersion.legacy { reasons["modelVersion"] = "" }
            if mv != SpatialModelVersion.legacy { reasons.removeValue(forKey: "modelVersion") }
        }
        if phase { warn.append("PHASE 下模型版本偏好强制回退为协方差 v1。") }
        if liveInput {
            warn.append("外部实时输入统一使用因果单窗 OnlinePrimaryAmbient（v1 公式，忽略 modelVersion），存在 N−H 帧固定延迟。")
        }
        let name = SpatialModelVersion.title(s.effectiveModelVersion)
        let algoLabel = alg == .classic ? "经典 PCA" : (alg == .enhanced ? "稳健 Wiener" : name)
        let summary = alg == .covarianceModel ? "\(algoLabel) · 像保真 \(pct(s.primaryImagePreservation)) · 起音 \(pct(s.primaryTransientProtection)) · 低频 \(pct(s.primaryBassProtection))" : "\(algoLabel) · \(s.stabilizeCenter ? "中央保护开" : "中央保护关")"
        for k in reasons.keys where reasons[k] == "" { reasons.removeValue(forKey: k) }
        return SpatialDspStageReport(stageID: .paDecomposition, state: .active, summary: summary, flow: "立体声 STFT → 协方差/特征值估计 → 主声 P 与环境残差 A（P + A = x）", warnings: warn, inactiveReasons: reasons, liveSupported: true)
    }

    private static func makeRefineSummary(s: SpatialSettings, cfg: SpatialPrepConfig, hasPA: Bool) -> String {
        guard hasPA else { return "精修未运行（前置分解未激活）" }
        var parts = [cfg.refinement == .off ? "无 NMF/WPE 精修" : "精修：\(cfg.refinement.label)"]
        if cfg.multiResolution { parts.append("多分辨率") }
        if cfg.confidenceProtection { parts.append("置信保护") }
        if cfg.stateSpacePrior { parts.append("E7 状态先验") }
        if cfg.refineContinuity { parts.append("E3 跨窗连续") }
        if cfg.understand { parts.append(s.experiments.nonBlockingMusicPrior ? "乐器辅助（淡入）" : "乐器辅助") }
        if cfg.streaming { parts.append("流式分块") }
        return parts.joined(separator: " · ")
    }

    private static func makeCovarianceInactiveReason(s: SpatialSettings, cfg: SpatialPrepConfig, sendStage: Bool) -> String {
        if !s.hasModel { return "需要协方差模型分解激活。" }
        if s.primaryImagePreservation >= 1 { return "声像保真 = 1，去相关被强制清零。" }
        if cfg.ambient == .multiband {
            if s.usesDirectionalSendCovariance { return cfg.directionalSendCovariance > 0 ? "" : "分频发送协方差强度为 0。" }
            if s.next.directionalSendCovarianceEnabled { return "分频发送去相关已开启但当前条件未满足。" }
            return cfg.covarianceStrength > 0 ? "" : "残余级目标协方差强度为 0。"
        }
        return cfg.covarianceStrength > 0 ? "" : (s.effectiveModelVersion == SpatialModelVersion.legacy ? "目标协方差强度为 0。" : "非 v1 模型只支持分频发送级去相关（需分频扩散）。")
    }

    private static func makeRoomSummary(s: SpatialSettings) -> String {
        guard s.effectiveRoomEnabled else { return "房间声学关闭（纯干声路径）" }
        if s.usesPhase { return "PHASE 工厂混响 · 预设 \(s.erPreset.canonical.rawValue)" }
        switch s.effectiveRoomEngine {
        case .jacket:
            return s.next.lateEnabled ? "Jacket 内嵌早反射 + 晚混响（烘入各声源过 HRTF）· 尺度 \(s.erPreset.canonical.rawValue)" : "Jacket 内嵌早反射（晚混响关闭）"
        case .apple:
            return s.next.lateEnabled ? "Apple Reverb 共享混响（仅前方声源发送）· \(s.erPreset.nativePresetName)" : "Apple Reverb 已关闭（无湿声）"
        case .rays:
            return "镜像反射点声源" + (s.next.lateEnabled ? " + Apple Reverb" : "（Apple Reverb 关）")
        case .calibrated:
            return "分频镜像早反射" + (s.next.lateEnabled ? (s.next.fdnEnabled ? " + 八向 FDN 晚混响" : " + Jacket 独立晚混响") : "（独立晚场关）")
        }
    }
}

// MARK: - Static preset linter (zero-render safety and configuration traps)

public enum SpatialPresetLinter {
    public static func check(
        _ s: SpatialSettings,
        peakProtection: Bool = true,
        normalization: Bool = false,
        ceilingDb: Double = -1.0,
        upsampling: Bool = true,
        factor: Int = 2,
        srcMode: SRCMode = .jacket,
        customBinauralActive: Bool = false
    ) -> [SpatialStaticCheck] {
        var out: [SpatialStaticCheck] = []
        func add(_ id: String, _ sev: SpatialCheckSeverity, _ title: String, _ detail: String, _ suggestion: String = "") {
            out.append(SpatialStaticCheck(id: id, severity: sev, title: title, detail: detail, suggestion: suggestion))
        }
        if !s.enabled {
            add("disabled", .info, "空间音频总开关关闭", "当前输出原始立体声；空间类参数仅作存储保留。")
        }
        if s.layout == .adaptive && s.adaptiveAmbientBlend <= 0 && s.enabled {
            add("pa-bypass-blend0", .warning, "总环境发送为 0，P/A 已被旁路", "离线播放不会运行任何 STFT 分解，所有分解/精修滑块都不改变干声。", "把总环境发送量调到 0.3 以上，或改用虚拟双音箱方案。")
        }
        if s.hasPA && s.effectiveAmbientMidSend <= 0 && s.effectiveAmbientSideSend <= 0 {
            add("pa-zero-sends", .info, "Mid 与 Side 环境发送同时为 0", "分解与精修仍在运行并消耗算力，但环境总线无输出，所有声音留在前方（外加房间湿声）。")
        }
        if s.primaryImagePreservation >= 1 && s.hasModel {
            add("ip-unity", .warning, "声像保真 = 1 关闭了方向聚焦与去相关", "代码强制 effectiveFocus = 0、covarianceStrength = 0，方向聚焦与目标协方差滑块即使非零也无效。", "将声像保真降到 0.9 以下可恢复聚焦与去相关。")
        }
        if s.hasModel && s.effectiveModelVersion == SpatialModelVersion.paramWiener && s.primaryImagePreservation != 0.35 {
            add("p2-fixed-mask", .info, "P2 基础掩膜不随声像保真滑块改变", "Wiener P2 使用固定基础像保真曲线（0.55 + 0.45×(1−相干度)），用户滑块仅影响后续聚焦和发送去相关。")
        }
        if s.hasPA && s.primaryAmbientAlgorithm != .covarianceModel && s.modelVersion != SpatialModelVersion.legacy {
            add("model-version-ignored", .info, "非协方差算法忽略模型版本偏好", "已选 PCA 或稳健 Wiener，存储的 modelVersion 仅作保留。")
        }
        if s.hasPA && s.primaryAmbientAlgorithm == .classic && (s.primaryTransientProtection != 0.65 || s.primaryBassProtection != 0.6) {
            add("pca-protection-ignored", .info, "经典 PCA 不读取瞬态/低频保护", "经典 PCA 只使用「稳定中央声像」开关。")
        }
        if s.usesPhase {
            add("phase-overrides", .warning, "PHASE 多项偏好被强制覆盖", "强制两点环境、协方差 v1 分解、关闭五方向/独立中置/流式/渐进/Apple 后级限幅；输出锁定系统默认设备采样率，不支持 WAV 导出。", "若需导出或完整模型特性，改用 HRTF HQ 或 Apple Auto。")
        }
        if (s.next.room == .rays || s.next.room == .calibrated) && s.effectiveRoomEngine == .apple {
            add("room-engine-fallback", .warning, "镜像房间在当前布局回落为 Apple Reverb", "M/S 三路等布局不支持镜像/分频镜像节点图，但存储偏好仍保留。")
        }
        if s.effectiveRoomEnabled && !s.hasRoomSend && !s.usesPhase {
            add("room-dry-send", .warning, "房间已开启但无湿声发送", "发送量为 0 或 Apple Reverb 总开关关闭，实际听不到人工房间湿声。")
        }
        if s.next.independentCenter && !s.next.nmfEnabled && s.layout == .adaptive {
            add("lcr-needs-nmf", .warning, "独立中置需要 NMF/EM 精修才能工作", "当前 NMF 未开启，独立中置已失效并回退为前方双音箱。", "开启 NMF/EM 精修，或改用五方向/双音箱布局。")
        }
        if s.next.understand && !AppleCapabilities.music {
            add("music-unavailable", .warning, "乐器辅助在此环境不可用", "Music Understanding 需要 macOS 27、对应编译 SDK 和 JacketAnalyzer；不满足时自动回退纯 DSP。")
        }
        if s.layout == .msThree {
            let cfg = SpatialPrepConfig(settings: s)
            if abs(cfg.bassMonoHz - s.bassMonoHz) > 1e-6 || abs(cfg.sideMidCrossoverHz - s.sideMidCrossoverHz) > 1e-6 || abs(cfg.hfSoftenFcHz - s.effectiveSideHighCrossoverHz) > 1e-6 {
                add("ms-crossover-order", .info, "M/S 分频点已在 DSP 内强制递增", String(format: "草稿存储 %.0f / %.0f / %.0f Hz，实际 DSP 分界为 %.0f / %.0f / %.0f Hz（不改写草稿）。", s.bassMonoHz, s.sideMidCrossoverHz, s.hfSoftenFcHz, cfg.bassMonoHz, cfg.sideMidCrossoverHz, cfg.hfSoftenFcHz))
            }
            if abs(cfg.hfSoftenFcHz - s.effectiveSideHighCrossoverHz) < 1e-6 && abs(cfg.bassMonoHz - s.bassMonoHz) < 1e-6 && abs(cfg.sideMidCrossoverHz - s.sideMidCrossoverHz) > 1e-6 {
                // covered above when differ from stored; kept simple
            }
        }
        if !s.trackingEnabled && s.nativeTracking {
            add("native-tracking-impossible", .error, "原生头追状态不一致", "nativeTracking 为真但 trackingEnabled 为假。")
        }
        if s.trackerSource == .system && s.trackingEnabled && !AppleCapabilities.headTracking {
            add("system-tracking-entitlement", .warning, "系统头追 entitlement 未签名", "当前签名不含 com.apple.developer.coremotion.head-pose，运行时会回退固定正前方。")
        }
        if s.trackingEnabled && customBinauralActive {
            add("hrir-tracking-conflict", .error, "自定义 HRIR 与头动追踪冲突", "静态卷积数据集不支持头动，追踪开启会阻止自定义后端生效。")
        }
        if !peakProtection {
            add("no-peak-protection", .info, "已关闭整曲峰值余量", "关闭保守的静态峰值累加衰减可避免预设间十几 dB 的响度落差；超出 0 dBTP 的数字余量由 Core Audio 后级衰减承担。")
        }
        if !peakProtection && !s.outputLimiter && !customBinauralActive && s.enabled {
            add("no-any-limiter", .info, "整曲峰值余量与 Jacket 后级限幅同时关闭", "探针按线性 DSP 路径评测，真峰值仅作信息展示，不作为安全门。")
        }
        if upsampling && factor == 4 && srcMode == .jacket {
            add("upsampling-4x-check", .info, "4× 升频受滤波器结构限制", "最小相位/混合相位或部分设计方法不支持 4× 时会自动回退 2× 或 Kaiser 线性相位。")
        }
        let cfg = SpatialPrepConfig(settings: s)
        if cfg.covarianceStrength > 0 && cfg.directionalSendCovariance > 0 {
            add("dual-covariance", .error, "残余级与发送级协方差同时非零", "违反去相关只施加一次的设计不变量。")
        }
        if out.isEmpty {
            add("all-clean", .pass, "静态参数检查通过", "未发现旁路陷阱、互斥冲突或强制回退；DSP 有效配置与请求一致。")
        } else if !out.contains(where: { $0.severity == .error || $0.severity == .warning }) {
            out.append(SpatialStaticCheck(id: "no-blocking", severity: .pass, title: "无阻断性冲突", detail: "上方为生效范围提示，不影响信号安全。"))
        }
        return out
    }

    /// Attempt to repair common configuration traps in-place without touching unrelated fields.
    public static func repairCommonTraps(_ s: inout SpatialSettings, peakProtection: inout Bool) {
        if s.layout == .adaptive && s.adaptiveAmbientBlend <= 0 {
            s.adaptiveAmbientBlend = 0.65
            if s.next.midSend <= 0 && s.next.sideSend <= 0 {
                s.next.midSend = 0.7
                s.next.sideSend = 0.9
            }
        }
        if s.next.independentCenter && !s.next.nmfEnabled && s.layout == .adaptive && !s.usesPhase {
            s.next.nmfEnabled = true
            if s.next.centerAllocation <= 0 { s.next.centerAllocation = 0.5 }
        }
        if s.primaryImagePreservation >= 1 && s.hasModel && (s.directionalFocus > 0 || s.next.covarianceStrength > 0) {
            s.primaryImagePreservation = 0.85
        }
        // Linear output (both peak headroom and limiter off) is an intentional
        // mode: Core Audio post-stage digital attenuation handles peaks > 0 dBTP.
        // Do not silently re-enable peakProtection here.
        s.normalize()
    }
}

private extension SpatialSettings {
    var ambientLabel: String { effectiveAmbient.rawValue }
}

private extension SpatialReverbPreset {
    var nativePresetName: String { "\(canonical.rawValue)" }
}
