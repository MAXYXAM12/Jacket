# Jacket DSP 逻辑层级与设置中心说明

适用版本：Jacket 0.18.1（Build 93，`kimi` 分支，未发布 GitHub Release 的本地验证版）。本文说明当前真实的 DSP 层级、参数目录、`SpatialPrepConfig` 语义与设置页信息架构。0.18.1 起 UI 彻底不再显示 L 编号；内部诊断 `inspect` 仍按 11 级建模用于探针与测试报告。

## 1. 当前处理链的关键规则

设置页把任务分组，DSP 规则则由 `SpatialSettings`、`SpatialPrepConfig` 与 `SpatialDspHierarchy.inspect(...)` 共同解释：

- **`midSend` / `sideSend` 不是前方音量增益**：`ResidualRouting.route` 计算 `mGain = midSend * adaptiveAmbientBlend`、`sGain = sideSend * adaptiveAmbientBlend`，将分解残差 `y` 按 Mid/Side 比例缩放为发送量（`mGain == sGain` 时直接缩放两路，否则 `mid = (a+b)*0.5*mGain`、`side = (a-b)*0.5*sGain`），再计算 `l = xL - y[0]`、`r = xR - y[1]`。未送入环境的部分留在前方主声。
- **总环境发送为 0 会旁路本地 P/A**：离线本地路径 `adaptiveAmbientBlend == 0` 时 `hasPA == false`，跳过 STFT 分解，前方直接复制干声（房间仍可能作用于前方）；外部实时输入中 `blend = 0` 仍运行因果 STFT（固定 `N - H` 帧延迟），只把环境输出乘成 0。
- **Mid 与 Side 发送同时为 0 不会旁路分解**：只要 `adaptiveAmbientBlend > 0`，分解照常运行并消耗 CPU，只是环境总线静音、所有成分留在前方。界面有效发送 `effectiveMidSend` / `effectiveSideSend` 与 `blend` 联动，编辑有效发送时保持互不干系（见 `SpatialEffectiveControls`）。
- **`primaryImagePreservation = 1` 会清零部分耦合参数**：`SpatialPrepConfig` 将协方差强度与方向聚焦按 `primaryImagePreservation` 折减，`ip = 1` 时它们输出为 0；宏观旋钮写入时将 `ip` 夹在 `<= 0.95`。
- **Wiener P2 不读基础声像保真滑块**：P2 基础掩膜使用冻结曲线 `0.55 + 0.45*(1 - coherence)`；`SpatialMacroControls` 在 P2 且不可调声像（`!canAdjustPAImage`）时给出未生效原因，不把旋钮静默变成空操作。
- **模型版本与算法族分离**：`primaryAmbientAlgorithm` 可选 `covarianceModel`、`enhanced`（稳健 Wiener）、`classic`（PCA）等内核；`classic` 与 `enhanced` 忽略 `modelVersion`。`SpatialModelVersion` 只剩 `legacy`（v1，`spatial-stack-v1`）、`paramWiener`（P2，`pa-param-wiener-v1`）、`priorAPES`（APES）三个 case，`selectable` 与 `known` 一致；E4 后验 Wiener 已删除。主声置信保护 `confidenceProtection` 只在协方差 `model == .legacy`（v1）且 `next.confidenceProtectionEnabled == true` 时开启；流式 `streaming` 只在协方差模型（`model`）下开启。
- **参数声源映射只作用于四向扩散**：`experiments.parametricScene` 经 `canUseParametricScene` 门控后写入 `SpatialPrepConfig.parametricScene`，只对 `.diffuse` 环境路由有意义。
- **纯 DSP 相干中置不依赖 NMF**：`usesIndependentCenter` 的精确条件为 `enabled && layout == .adaptive && adaptiveAmbientBlend > 0 && primaryAmbientAlgorithm == .covarianceModel && next.independentCenter && next.centerAllocation > 0`。`SpatialPrepConfig.centerAllocation` 只在条件成立时取比例，否则为 0。
- **房间引擎只有 2 个且存在布局回退**：`RoomEngine` 只剩 `.apple`（默认，`"Apple Reverb"`）与 `.calibrated`（`"分频镜像 + Jacket 晚混响"`）。在非 `.adaptive` / `.directStereo` 布局（如 `.msThree`）下，`effectiveRoomEngine` 遇到 `.calibrated` 回退为 `.apple`，存储偏好保留。`roomEnabledAcrossLayouts` 是计算属性，getter 在 `adaptive` 读 `next.adaptiveRoom`、其它读 `erEnabled`，setter 同时写这两个字段。
- **自定义 HRIR/BRIR 是全替代**：生效时跳过 P/A、M/S、房间与镜像等常规声源路径，对干声做固定头位卷积；要求采样率匹配、关闭房间与头追。
- **M/S 分频点在草稿与 DSP 中不同**：`SpatialPrepConfig.init` 内强制递增（`bass` 夹在 40–300 Hz，`mid` 至少 `bass + 100`，`hfSoftenFcHz` 至少 `mid + 500`），草稿显示值与 DSP 实际分界可能不同。
- **外部实时输入走独立因果路径**：`OnlinePrimaryAmbient` v1 在线公式与 ±3000 ppm ASRC，因果单窗；不经过离线 LCR/多核整曲准备。

## 2. 内部 11 级诊断模型与界面 4+2 菜单的区别

### 内部诊断仍保留 11 级

`Sources/JacketCore/SpatialDspHierarchy.swift` 中 `SpatialDspStageID` 仍是 11 个 case 的 `String` 枚举，`code` 仍返回 `"L0"` 到 `"L10"`。这些值只用于 `inspect` 报告标识、链路数据与测试断言，**不在空间调校、双耳与头动或声音主页链路图 UI 中显示**。

`SpatialDspHierarchy.inspect(...)` 返回固定顺序的 11 个 `SpatialDspStageReport`，每个包含：

- `stageID` / `code`（内部标识）/ `title` / `state`（`.active`、`.partial`、`.bypassed`、`.fallback`、`.unavailable`）；
- `summary`（当前实际行为的一句话摘要）与 `flow`（信号流向）；
- `warnings: [String]`（针对当前草稿的静态风险与覆盖提示）；
- `inactiveReasons: [String: String]`（**键不存在表示该参数此刻真正生效；键存在则给出未生效原因**）。

### 内部阶段、80 键目录与 UI 落点对照

参数目录 `SpatialDspHierarchy.parameterCatalog` 共 **80 个唯一键**，与 `SpatialSettingsView.parameterControl(for:reasons:proxy:)` 中 `switch key` 的 **80 个 case** 严格 1:1（已用 Python 正则核对集合相等、无重复）。

| 内部 `SpatialDspStageID` case | 内部 `code` | `title` | 目录键数 | 当前 UI 落点（不显示 code） |
| --- | --- | --- | ---: | --- |
| `decode` | `L0` | 解码与声道 | 2 | `enabled` 在「空间调校」工具行总开关；`layout` 在「前方布局」菜单拓扑卡 |
| `upsampling` | `L1` | 升频与采样率转换 | 4 | 「升频与滤波」页（`src`，`isGlobalDSP` 全局参数） |
| `staticLevel` | `L2` | 干声电平预处理 | 3 | 「输出与电平」页（`output`，`isGlobalDSP` 全局参数） |
| `paDecomposition` | `L3` | 主声 / 环境分解 | 6 | 「空间调校 → 分解与保护」菜单 |
| `paRefinement` | `L4` | 分解保护与分块 | 2 | 「空间调校 → 分解与保护」菜单（另含非目录的渐进起播与独听控件） |
| `ambienceSend` | `L5` | 环境发送与分频 | 20 | 「空间调校 → 环境发送」菜单 |
| `frontAllocation` | `L6` | 前方布局与几何 | 12 | 「空间调校 → 前方布局」菜单（含相干中置开关与比例） |
| `roomAcoustics` | `L7` | 房间声学 | 11 | 「空间调校 → 房间声学」菜单 |
| `binauralRender` | `L8` | 双耳渲染 | 1 | 「双耳与头动 → 双耳渲染」菜单（简洁卡另显示静态 HRTF HQ 信息） |
| `headTracking` | `L9` | 头动与听者姿态 | 17 | 「双耳与头动 → 头动追踪」菜单（简洁卡含追踪来源与灵敏度） |
| `spatialOutput` | `L10` | 余量与后级限幅 | 2 | 「输出与电平」页（`spatialHeadroom` 与 `outputLimiter`） |

按内部 `stage` 汇总的 80 个键清单：

- `decode`（2）：`enabled`、`layout`
- `upsampling`（4）：`upsampling`、`converter`、`factor`、`designSpec`
- `staticLevel`（3）：`peakProtection`、`ceilingDb`、`normalization`
- `paDecomposition`（6）：`primaryAmbientAlgorithm`、`modelVersion`、`primaryImagePreservation`、`primaryImbalanceConstraint`、`primaryAmbientLearning`、`primaryStatisticalShrinkage`（标题「统计置信收缩」，`tier = .advanced`）
- `paRefinement`（2）：`next.confidenceProtectionEnabled`、`streamingAnalysis`
- `ambienceSend`（20）：`adaptiveAmbientBlend`、`effectiveMidSend`、`effectiveSideSend`、`next.midSend`、`next.sideSend`、`next.ambient`、`next.ambientAngle`、`next.diffusionAmount`、`experiments.parametricScene`、`bassMonoEnabled`、`bassMonoHz`、`sideMidCrossoverHz`、`hfSoftenFcHz`、`sideLowGainDb`、`sideMidGainDb`、`sideUpperMidGainDb`、`sideHighGainDb`、`naturalCrossfeedDb`、`naturalDelayMs`、`naturalCutoffHz`
- `frontAllocation`（12）：`sideAzimuthDeg`、`speakerRadiusMeters`、`sideDistanceFactor`、`distanceReferenceMeters`、`distanceRolloffFactor`、`sideElevationMeters`、`centerElevationMeters`、`centerDistanceFactor`、`next.independentCenter`、`next.centerAllocation`、`centerGain`、`sideGain`
- `roomAcoustics`（11）：`roomEnabledAcrossLayouts`、`next.room`、`erPreset`、`sideReverbBlend`、`centerReverbBlend`、`earlyLevelDb`、`lateLevelDb`、`lateRt60Seconds`、`lateDampingHz`、`next.lateEnabled`、`next.fdnEnabled`（`next.fdnEnabled` 提升为 `.advanced`）
- `binauralRender`（1）：`customHRIR`（后端选择器 `next.backend` 已从目录移除，`next.backend` 枚举只剩 `.hrtfHQ`）
- `headTracking`（17）：`listeningPose`、`trackerSource`、`trackingEnabled`、`manualYawEnabled`、`manualYawDeg`、`sensitivity`（标题「头动追踪灵敏度」，`tier = .advanced`）、`maxYawDeg`、`smoothing`、`next.predictionMS`、`next.translation`、`oneEuroMinCutoff`、`oneEuroBeta`、`oneEuroDerivativeCutoff`、`pitchSign`、`rollSign`、`experiments.softYawLimit`、`yawOverride`
- `spatialOutput`（2）：`outputLimiter`、`spatialHeadroom`

### 信号流程对照（去掉编号后的逻辑链）

```text
本地解码 / 外部进程 Tap 输入
  │
  ▼
解码与空间拓扑（enabled / layout；自定义 HRIR 分支在此替代常规空间图路径）
  │
  ▼
升频与 SRC（Jacket 多相 FIR / 系统 SRC；外部输入仅 ±3000 ppm ASRC）
  │
  ▼
干声静态电平（整曲 LUFS/TruePeak 测量 → 只衰减的峰值余量 / 向下响度归一）
  │
  ▼
P/A 分解与保护（仅 adaptive 且 blend > 0：协方差 v1 / Wiener P2 / APES / 稳健 Wiener / 经典 PCA；
  │              纯分解直通，无 NMF/WPE 精修、无 Music Understanding 引导、无多分辨率与 E7）
  ▼
环境发送与相干中置（ResidualRouting.route → LateField.fill → ResidualRouting.allocate → Mapper.fill）
  │
  ▼
前方几何与映射（双音箱 / 相干中置 / M/S 三路 → SpatialScene.Mapper → 环境 quad/points/diffuse 总线）
  │
  ▼
房间声学（二选一：Apple AVAudioEnvironmentNode 共享混响；或分频镜像早反射点源 + 独立晚场 LateField）
  │
  ▼
双耳渲染（AVAudioEnvironmentNode，HRTF HQ；或自定义 HRIR/BRIR 固定头位卷积替代分支）
  │  ▲ 头动姿态只改 listener 朝向（或原生头追开关），不改声源世界坐标
  ▼
余量与后级（SpatialHeadroom 静态余量 → 镜像功率补偿 → 可选 outputLimiter → 输出 DAC）
```

## 3. `SpatialPrepConfig` 现存字段与语义

`SpatialPrepConfig` 是处理器读取的规范化配置快照，不等于 UI 存储的全部字段；`init(settings:)` 会把当前布局/模型下不生效的参数归一到默认值，避免拖动无关滑块触发不必要的重解码/重渲染。

### 主要路由与开关字段

| 字段 | 语义与来源 |
| --- | --- |
| `layout: SpatialLayout` | 4 个布局之一：`adaptive` / `directStereo` / `msThree` / `crossfeed`（`selectableModes` 同四项） |
| `midSend` / `sideSend` | 有效残差 Mid/Side 发送比例（`decomposing` 时取 `next.midSend` / `next.sideSend`，否则 1） |
| `adaptiveAmbientBlend` | 自适应环境总混合比例（非 `adaptive` 时取默认值） |
| `ambient: AmbientRoute` | 3 个路由之一：`.quad` / `.points` / `.diffuse`（`selectableRoutes` 同三项；`NextOptions.ambient` 默认 `.quad`，`adaptiveReference` 设 `.points`） |
| `diffusionAmount` | 四向扩散去相关强度 |
| `parametricScene: Bool` | 参数声源映射开关（仅 `canUseParametricScene` 为真时开启，限 `.diffuse`） |
| `streaming: Bool` | 流式分块分析开关（仅协方差模型下生效） |
| `separateTail: Bool` | 是否独立生成晚场尾音（`usesCalibratedRoom && next.lateEnabled`） |
| `fdnEnabled: Bool` | 八向 FDN 晚场开关（`tail && next.fdnEnabled`） |
| `centerAllocation: Double` | 相干中置比例（`usesIndependentCenter` 成立时取 `next.centerAllocation`，否则 0） |
| `modelVersion: SpatialModelVersion` | `legacy` / `paramWiener` / `priorAPES` |
| `confidenceProtection: Bool` | 主声置信保护（仅协方差 v1 模型且 `next.confidenceProtectionEnabled` 开启） |

### 保护、声像、M/S 与房间参数字段

- **固定内部常量化字段（存储层与目录滑块已删）**：`stabilizeCenter = true`、`primaryTransientProtection = 0.65`、`primaryBassProtection = 0.6` 由 `SpatialPrepConfig` 直接传固定值；HF 柔化内部也固定开启（`hfSoftenEnabled = true`、`hfSoftenDb = -5`），用户只能调截止频率 `hfSoftenFcHz`。注意：这些字段名在 `SpatialPrepConfig` 结构体内部仍存在，但已不是 `SpatialSettings` 的可调存储项。
- **P/A 参数**：`primaryImbalanceConstraint`（稳健 Wiener `enhanced` 下读取）、`primaryAmbientLearning` 与 `primaryImagePreservation`（协方差模型下读取）、`primaryStatisticalShrinkage`（统计置信收缩，`.advanced`）、`centerGain` / `sideGain`（M/S 三路增益）。
- **M/S 分频与 Crossfeed**：`bassMonoEnabled`、`bassMonoHz`、`sideMidCrossoverHz`、`sideLowGainDb`、`sideMidGainDb`、`sideUpperMidGainDb`、`sideHighGainDb`、`hfSoftenFcHz`，以及 `naturalCrossfeedDb`（取 `activeCrossfeedGain`）、`naturalDelayMs`（取 `activeCrossfeedDelay`）、`naturalCutoffHz`（取 `activeCrossfeedCutoff`）。Crossfeed 参数只在 `layout.usesCrossfeed` 时取用户值，否则取默认。
- **房间字段**：`roomPreset`（`erPreset.canonical`）、`lateRt60Seconds`、`lateLevelDb`、`lateDampingHz` 只在 `tail`（分频镜像独立晚场开启）时取用户设置，否则取默认值。其中 RT60 / 阻尼只用于 `LateField`（Apple 工厂混响不读）。`earlyLevelDb` 不在 `SpatialPrepConfig` 内，而由渲染/方向房间路径（`DirectionalRoom.earlySend`）读取。
- **明确不再存在的 `SpatialPrepConfig` 字段**：不再有 `roomEnabled` / `roomLateEnabled` 这类房间开关副本，也不再有 `earlyDelayMs`、`transientProtection`（房间瞬态保护）、`lateSendBudgetEnabled` 等已随旧 Jacket 内嵌房间或附加开关删除的字段。`SeparateTail` 对应的晚场是否生成直接由 `separateTail` 表达。

## 4. 纯 DSP 相干中置在准备管线中的位置

相干中置实现在 `Sources/JacketCore/ResidualRouting.swift`（纯 Swift，`ResidualRouting.allocate`），替代已删除的旧 C++ `jacketAllocateCenter` 导出和 `Window.center` 累加路径。离线两条准备路径调用顺序完全一致：

- `SpatialPreprocessor` 的 `commit(_ batch:)`（及尾部 `tailFrames` span 处理）；
- `WindowedPreparation` 的批次提交与尾部 span 处理。

两者内部顺序均为：

```text
ResidualRouting.route(...)              // 计算环境发送并更新主声 l/r（front = input - sentResidual）
  → late?.fill(l, r, lateTail, ...)     // 从主声抽取并填充分频镜像独立晚场 LateField（若 separateTail）
  → ResidualRouting.allocate(l, r, center, span, centerAllocation, rate, &centerState, ...)
  → mapper.fill(...)                    // WindowedPreparation 中名为 scene.fill：把主声与环境映射到各总线
```

关键点：

1. **先路由环境、再抽中置、后填映射**：`allocate` 作用于 `route` 之后的前方主声 `l`/`r`（此时环境残差已按发送比例分出），并在 `Mapper.fill` 之前完成，使中央总线 `center` 和左右前方总线一起交给后续场景映射/声源缓冲。
2. **跨 span 连续包络**：`CenterState`（`em`、`es`、`initialized`）在整曲/窗口准备过程中持续复用，40 ms 一阶平滑系数 `1 - exp(-1 / (rate * 0.04))`，首样本初始化避免起步瞬态。首帧或 `amount <= 0`（无中置或 `center` 指针为空）直接安全返回。
3. **覆写而非累加**：`center[i] = Float(d)`，随后 `l[i] -= cf`、`r[i] -= cf`。流式 overlap-add 下中置总线由 `allocate` 覆盖写出，不会因多窗重叠而重复累加导致幅度膨胀；折叠满足 `l' + center = l`、`r' + center = r`。

## 5. 房间信号流（2 个引擎）

### `apple`（Apple Reverb，默认）

- 走 `AVAudioEnvironmentNode.reverbParameters`（系统 Apple 工厂混响预设，预设由 `erPreset` 对应选择），作为 `SpatialRenderer` 中共享环境节点的混响接收前方声源发送。
- `next.lateEnabled` 在 UI 标签为 **「启用 Apple Reverb」**：为 `false` 时整个 Apple 湿声关闭（`hasRoomSend` 变 false）。
- 真正强效的参数是 `sideReverbBlend`（侧混响发送比例）与 `next.lateEnabled`；`lateLevelDb` 与 `erPreset` 被读取但单因子影响弱；`lateRt60Seconds` / `earlyLevelDb` / `lateDampingHz` 不被 Apple 工厂预设读取，`inspect` / linter 的 `inactiveReasons` 明确写出这一点，静态检查与 `SpatialOptimizer` 基因 `isActive` 保持一致。
- `SpatialRoomProcessor.earlyTaps` 在 Apple 下返回空数组（不伪造工厂 IR 的早反射 tap），`measureLateDecay` 只对分频镜像独立晚场有效；Apple 下 UI 衰减预览区显示说明文字。

### `calibrated`（分频镜像 + Jacket 晚混响）

- 有效条件：`usesCalibratedRoom`（布局与房间开关满足，且 `effectiveRoomEngine == .calibrated`）。
- **早反射**：`SpatialRenderer` 内用带独立 EQ 的镜像点声源（EQ + mixer 点源节点链）播放早反射；固定 **6 条一阶镜像路径**（左右严格对称，二阶反射 `extraReflections` 与微时差 `staggeredReflections` 已删）。`SpatialRoomProcessor.earlyTaps` 仅在 `usesCalibratedRoom` 时返回这些一阶镜像路径；`earlyLevelDb` 由 `DirectionalRoom.earlySend` 读取。
- **晚场**：`LateField`（`SpatialRoomProcessor` 中保留）独立生成晚场床 `lateBed` / 尾音缓冲，`SpatialPrepConfig.separateTail` 开启时分配；`next.fdnEnabled == true` 时生成 **8 通道 FDN** 并由 8 路 `latePoints` 播放器送入环境节点，否则生成 **2 通道**晚场并由单个 `latePlayer` 播放。`next.lateEnabled` 在 UI 标签为 **「晚混响开关」**：只关独立晚场（`separateTail = false`），保留镜像早反射。
- `SpatialRoomProcessor` 的旧 `FrontRoom`、`process` 静态入口、`State.process` 湿声混合、`earlyTapDelays` 已删除，`State` 变为纯晚场延迟网络（`lateSample`）；镜像点声源只由 `usesCalibratedRoom` 驱动，`usesRays` 已删除。房间卡片可测量独立晚场衰减曲线并查看各源早反射时延/频段电平。

## 6. 已删除模块、文件与保留项核对

### 已删除文件与导出清单

以下文件已删除，不再是现存源码文件（也不得作为现存依赖引用）：

- `Sources/JacketCore/FrontPanner.swift`（五方向布局）
- `Sources/JacketCore/SpatialStateSpaceModel.swift`（E7 `stateSpacePrior`）
- `Sources/JacketCore/AdaptiveDiffusion.swift`（自适应/分频扩散路由 `.multiband`）
- `Sources/JacketCore/PosteriorPrimaryAmbientProcessor.swift`（E4 后验 Wiener）
- `Sources/JacketCore/PhaseTransport.swift`（PHASE 传输与渲染）
- `Sources/JacketCore/LateSendBudget.swift`（中低频避让 `lateSendBudgetEnabled`）
- `Sources/JacketCore/SpatialContinuitySupport.swift`（E3 精修连续性）
- Music Understanding 链路文件（`MusicGuidance.swift`、`MusicPriorPersistence.swift`、`Sources/JacketAnalyzer/Analysis.swift` 及对应逻辑；纯 DSP `route` 独立保留在新增的 `ResidualRouting.swift`）
- `Sources/JacketResearch/Refine.cpp`、`Refine.inc` 与 `jacketRefine*` / 旧 C++ `jacketAllocateCenter` 导出；多分辨率 `MultiResolutionAnalysis`
- 旧测试与预设：`Tests/RefinementLab`、`Tests/JacketTests/DiffusionChecks.swift`、`SeparationChecks.swift`、`RefinementChecks.swift`（含 CLI 入口）、`Tests/Portable/LateSendBudgetChecks.swift`、`Jacket-F-Focus.json`、`Experiments/013a` / `013b` / `013d` 预设目录（现预设候选 22 个 JSON，`--combination-gate` 断言 `>= 20`）。

### 仍保留但易被误判的功能

- **本机偏航方向校准**：`NextOptions` 内私有存储 `cameraYawOverride` / `motionYawOverride`，公开访问器 `yawOverride(for:)`，目录键 `yawOverride`。校准 UI 与 `HeadYawCalibration` 实际读取它，把不同传感器的旋转正负方向映射到 Jacket 世界坐标。字段、校准按钮与 JSON 编解码均保留，不是死调试开关。
- **`stereoBed` 测量连接**：`SpatialRenderer` 内部 `stereoBed: Bool` 与 `bedPlayer.sourceMode = .ambienceBed` 链接到 `environment`，仅供离线参考核 `bedFromL`/`bedFromR`、参考耳谱与去相关行做立体声→HRTF 测量；不存在 `SpatialLayout.ambienceBed` 用户布局。`SpatialCalibration` 的 `three3` 映射到 LCR 3 总线，`SpatialAudit.fiveDirectionEnergy` 只是模拟诊断字段。
- **`SpatialParameterPredictor`**：离线空间参数寻优预测器，与已删的 Music Understanding 乐器引导无关，完整保留。

## 7. 静态参数体检与寻优一致性

`SpatialPresetLinter.check(...)` 不渲染音频即可给出结构化 `SpatialStaticCheck` 列表（`.pass` / `.info` / `.warning` / `.error`），供「声音主页」静态健康条、「空间调校」面板内警告与一键修复、「探针与评测 → 体检与对比」三处共用。

0.18.1 规则变化：

- 删除 `lcr-needs-nmf` 规则与「LCR 自动开 NMF」修复逻辑；删除 `phase-overrides` 规则（PHASE 已不存在）。
- `room-engine-fallback` 只在 `next.room == .calibrated && effectiveRoomEngine == .apple` 时提示（非 `.adaptive` / `.directStereo` 布局下的引擎回退），不再为已删的 Jacket 内嵌或 `rays` 引擎误报。
- Apple 下 `lateRt60Seconds` / `lateDampingHz` / `earlyLevelDb` 的 `inactiveReasons` 写明 Apple 工厂预设不读取它们；`SpatialOptimizer` 对应基因 `isActive` 与 `inactiveReasons` 完全一致（`--spatial-lab-core` 断言活跃基因在 `inspect` 中无 `inactiveReason`）。
- `repairCommonTraps` 只做非破坏性修复：恢复非零 P/A 总发送、在 `primaryImagePreservation = 1` 锁死耦合旋钮时降到安全值并 `normalize()`；**不改动 `peakProtection`**（纯线性输出是有意选择，余量交由 Jacket 之后的 Core Audio 数字衰减承担）。

## 8. 设置信息架构与三层视图

设置外壳 `SettingsNavItem.all` 按 4 组 11 项组织（导航页 ID）：

| 分组 | 页面（导航 ID） | 作用 | 兼容的旧导航 ID |
| --- | --- | --- | --- |
| 聆听 | 声音主页 `home` | 4 张一键听感目标卡、5 个宏观旋钮、无编号实时链路透视、静态健康提示 | — |
| 聆听 | 参数预设 `presets` | 4 个内置精选预设、载入草稿、导出 JSON 与我的预设库 | `presets` |
| 空间与测量 | 空间调校 `spatial` | `SpatialStudioScope.spatialMain`：4 个分段菜单 + 简洁/进阶/专家 | `advanced` |
| 空间与测量 | 双耳与头动 `binaural` | `SpatialStudioScope.binauralHead`：2 个分段菜单 + 简洁/进阶/专家 | — |
| 空间与测量 | 探针与评测 `lab` | 体检与对比、统筹寻优、方向与标定、链路检查 | `probe` |
| 设备与信号 | 输出与电平 `output` | 设备/独占/音量、整曲电平与峰值余量、`outputLimiter` 后级限幅（`levelsCard`） | `basic`、`levels` |
| 设备与信号 | 升频与滤波 `src` | 4 个质量预设卡与全部 SRC/FIR 参数、频响/相位/冲激图 | — |
| 设备与信号 | 外部输入 `live` | `LiveInputView` 实时输入与限制说明 | — |
| 系统 | 播放诊断 `status` / 外观 `appearance` / 关于 `about` | 实际执行链路诊断、主题外观、版本与许可 | 同名 |

注：`spatialMain` / `binauralHead` 是 `SpatialStudioView` 的作用域（`SpatialStudioScope`）枚举 case；导航项 ID 分别是 `spatial` / `binaural`。

### 菜单式单面板与三层行为

- **分段菜单**：两个 `SpatialStudioView` 作用域顶部均为 `.pickerStyle(.segmented)`，样式和 padding 与「探针与评测」一致。切换页签只渲染当前菜单对应的面板（`spatialMain` 的「分解与保护」合并展示 `paDecomposition` 与 `paRefinement` 模块；`layout` 放在「前方布局」拓扑卡），切换时滚动视图回顶。
- **无 L 编号**：阶段徽章、跳转胶囊、卡片编号字样和主页链路图编号列全部移除。卡片只保留标题、状态胶囊、`summary` 与 `flow` 等信息。
- **简洁层**：显示核心控制卡，不显示一堆灰掉的无关滑块。「头动追踪」简洁卡直接包含姿态模式、`trackerSource` 下拉与「头动追踪灵敏度（偏航增益 0.2×–3.0×）」滑块，并注明手动来源生效、Apple 系统托管头追由原生处理；「双耳渲染」简洁卡显示静态 HRTF HQ 信息；「房间声学」简洁卡提供房间引擎与房间开关（标签按引擎切换为「启用 Apple Reverb」或「晚混响开关」）。
- **进阶层 / 专家层**：在当前菜单内展示默认展开、无编号徽章的模块卡（标题 + 状态胶囊 + `summary` + `flow`）与对应 `parameterControl` 控件；未生效参数显示 `inactiveReasons` 原因与可行的满足建议。`next.fdnEnabled` 与 `sensitivity`（目录项）位于进阶层（简洁卡显式提供的灵敏度控件同样可用）；相干中置比例 `next.centerAllocation` 开启时默认 0.35（实测最小代价档），功能开关本身默认关闭，界面文案统一为「纯 DSP 相干中置」。`outputLimiter` 实体开关在「输出与电平」`levelsCard`（锚点 `param:outputLimiter`）。
- **共享草稿模型**：`SpatialDraftStore` 由设置外壳持有，跨「空间调校」「双耳与头动」与预设/探针页存活。底部草稿栏标明本次应用属于 `.live`（实时参数立即生效）/ `.graph`（复用已准备 PCM 重连渲染器）/ `.audio`（重新准备当前曲目，保留进度与暂停状态），并提供「撤销」「应用更改（⌘↩）」。头动校准按钮直接作用于 `player` 与渲染器并只把校准字段同步回草稿，不覆盖其它未应用草稿字段；探针寻优候选只「写入空间草稿」，确认应用后才影响播放。`isGlobalDSP` 的升频/电平参数直接写 `player` 全局偏好并标注「全局」。设置窗口支持自由缩放与布局自适配。

### 全文搜索与锚点跳转

`SettingsSearchEngine` 索引 11 个导航页名称与关键词、探针中心功能落点、声音主页目标卡与宏观旋钮，以及全部 **80 个**目录参数（匹配通俗中文名、英文/技术名、效果说明与关键词，词间 AND、大小写不敏感）。

点击搜索结果时：

1. `canonicalPageID` 把旧导航 ID 归一（`advanced → spatial`、`probe → lab`、`basic/levels → output`）；
2. 非空间页参数（升频 `src`、电平与 `outputLimiter` 所在 `output`）直接跳对应独立页；
3. 空间/双耳/头动参数按 `stage` 与 `key` 定位到 `spatial` 或 `binaural` 页，并由 `SpatialStudioView.applyAnchor` 自动切到所属菜单页签、选择**能实际渲染该控件的最低层级**，用 `ScrollViewReader` 滚到 `.id("param:<key>")` 并高亮约 3.5 秒（`outputLimiter` 锚点 `param:outputLimiter` 落在 `output` 页开关上）；
4. 参数若因当前草稿状态未生效，行内同时显示 `inactiveReasons` 原因。

### 宏观听感旋钮（`SpatialMacroControls`）

5 个宏观旋钮不新增存储字段，写入前统一 `normalize()`：

| 旋钮 | 自适应（P/A）映射 | 其它布局映射 | 关键保护 |
| --- | --- | --- | --- |
| 声场外化与宽度 `width` | 联动 `sideAzimuthDeg`（24→46°）、`ambientAngle`（105→145°）与有效 Side 环境发送（0.3→0.9） | M/S：音箱角 + Side 分频增益；Crossfeed：`activeCrossfeedGain`；双音箱：`sideAzimuthDeg` | 不旁路 P/A；无点声源且非 Crossfeed 布局报未生效 |
| 主体聚焦与清晰度 `focus` | 非 P2 联动 `primaryImagePreservation`（上限 0.95）与有效 Mid/Side 发送；P2 只调有效发送，不可调声像时给出原因 | M/S：`centerGain` 与 Side 分频增益 | 不让 `ip` 到 1；非自适应/非 M/S 布局报未生效 |
| 环境包围量 `ambience` | 等比缩放有效 Mid/Side 发送，保持当前配比 | 非 `adaptive` 或未开启空间显示未生效原因 | 不意外把总环境发送归零旁路 P/A |
| 房间湿润感 `roomWet` | 读 `sideReverbBlend` 与 `lateLevelDb`；写时开房间并联动发送与晚混响/Apple Reverb 电平 | 布局不支持人工房间时显示未生效原因 | 湿声比例夹在安全上限内 |
| 低频紧实度 `bassTightness` | 仅 M/S 三路生效（自适应下的低频保护已固定为默认常量） | M/S：联动 `bassMonoEnabled` 与 `bassMonoHz`（40–300 Hz 单声道分界） | 非 `msThree` 布局返回未生效原因（“自适应分解保护已固定为合理默认值”） |

## 9. 源码索引（现存核心文件）

- `Sources/JacketCore/SpatialDspHierarchy.swift`：11 个内部阶段诊断 `inspect`、80 键 `parameterCatalog`、静态体检规则；
- `Sources/JacketCore/ResidualRouting.swift`：纯 DSP `ResidualRouting.route` 残差路由与 `ResidualRouting.allocate` 相干中置（含 `CenterState` / `Sender`）；
- `Sources/JacketCore/SpatialSettings.swift` / `AppleSpatialOptions.swift`：`SpatialSettings`、`SpatialPrepConfig`、3 个 `AmbientRoute`、4 个 `SpatialLayout`、2 个 `RoomEngine` 与本机偏航校准字段；
- `Sources/JacketCore/SpatialPreprocessor.swift` / `WindowedPreparation.swift`：离线整曲/分块准备，按 `route → late.fill → allocate → Mapper/scene.fill` 顺序调用；
- `Sources/JacketCore/SpatialRoomProcessor.swift` / `SpatialRenderer.swift`：分频镜像 `LateField` 晚场、Apple 共享混响与 EQ+mixer 镜像点源连接；
- `Sources/JacketCore/SpatialMacroControls.swift`：5 个宏观旋钮映射；`SettingsNavigationCore.swift`：页面模型与全文搜索；
- `Sources/Jacket/SpatialSettingsView.swift`：`SpatialStudioScope`（`spatialMain` / `binauralHead`）、菜单式 `SpatialStudioView` 与 80 case `parameterControl`；`SettingsView.swift`、`SoundHomeView.swift`（无编号链路图）、`BasicSettingsView.swift`（`levelsCard` 内 `outputLimiter`）、`SnapshotRenderer.swift`（离屏快照与 resize 自检）。
