# Jacket DSP 逻辑层级与设置中心说明

适用版本：Jacket 0.18.1（Build 97，`kimi` 分支，未发布 GitHub Release 的本地验证版；Build 97 新增 `CIN-1`/`OUT-1` 两款极端预设（内置扩为 8 个，目录仍 81 键）、PHASE 自动旁路 Hog 独占、非 Hog 自动同步设备标称采样率、Hog 暂停 1.5 秒自动释放与播放重独占；Build 96 新增按源时钟家族独立滤波 `filter44k`/`filter48k`、6 个内置预设统一配套 Jacket 2×、按内置/外置设备与空间开关区分的采样率策略 `UpsamplingDevicePolicy`；Build 93 首次建立 80 键与纯 HRTF HQ 目录，Build 94 重新加入 PHASE 实验后端与 `next.backend` 变为 81 键，Build 95 将两款外部化预设默认头动追踪开启并设灵敏度 2.0、内置预设扩为 6 个（新增 `CTR-1`/`CTR-2` 中心结像稳定预设）并加入「中心结像稳定」评测目标）。本文说明当前真实的 DSP 层级、参数目录、`SpatialPrepConfig` 语义与设置页信息架构。0.18.1 起 UI 彻底不再显示 L 编号；内部诊断 `inspect` 仍按 11 级建模用于探针与测试报告。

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
- **外部实时输入走独立因果路径**：`OnlinePrimaryAmbient` v1 在线公式与 ±3000 ppm ASRC，因果单窗；不经过离线 LCR/多核整曲准备，并强制使用 `HRTF HQ` 后端。
- **双耳后端默认 `HRTF HQ`，可选实时实验 `PHASE`**：`canUsePhase = (layout == .directStereo || layout == .adaptive)`，`effectiveBackend = canUsePhase ? next.backend : .hrtfHQ`；M/S 三路、Crossfeed、外部实时输入与离线/手动渲染模式均回退 `HRTF HQ`（`inspect` 给出对应原因）。自定义 HRIR 激活时替代双耳后端。PHASE 只在本地播放、非手动渲染模式下创建 `PhaseTransport`，输出到系统默认输出设备；离线导出与离线评分固定用 `HRTF HQ`（请求 PHASE 时显式写入代理 notes）。

## 2. 内部 11 级诊断模型与界面 4+2 菜单的区别

### 内部诊断仍保留 11 级

`Sources/JacketCore/SpatialDspHierarchy.swift` 中 `SpatialDspStageID` 仍是 11 个 case 的 `String` 枚举，`code` 仍返回 `"L0"` 到 `"L10"`。这些值只用于 `inspect` 报告标识、链路数据与测试断言，**不在空间调校、双耳与头动或声音主页链路图 UI 中显示**。

`SpatialDspHierarchy.inspect(...)` 返回固定顺序的 11 个 `SpatialDspStageReport`，每个包含：

- `stageID` / `code`（内部标识）/ `title` / `state`（`.active`、`.partial`、`.bypassed`、`.fallback`、`.unavailable`）；
- `summary`（当前实际行为的一句话摘要）与 `flow`（信号流向）；
- `warnings: [String]`（针对当前草稿的静态风险与覆盖提示）；
- `inactiveReasons: [String: String]`（**键不存在表示该参数此刻真正生效；键存在则给出未生效原因**）。

### 内部阶段、81 键目录与 UI 落点对照

参数目录 `SpatialDspHierarchy.parameterCatalog` 共 **81 个唯一键**，与 `SpatialSettingsView.parameterControl(for:reasons:proxy:)` 中 `switch key` 的 **81 个 case** 严格 1:1（已用 Python 正则核对集合相等、无重复）。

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
| `binauralRender` | `L8` | 双耳渲染 | 2 | 「双耳与头动 → 双耳渲染」菜单（简洁层菜单 0 含 `next.backend` 选择器与自定义 HRIR 控件） |
| `headTracking` | `L9` | 头动与听者姿态 | 17 | 「双耳与头动 → 头动追踪」菜单（简洁卡含追踪来源与灵敏度） |
| `spatialOutput` | `L10` | 余量与后级限幅 | 2 | 「输出与电平」页（`spatialHeadroom` 与 `outputLimiter`） |

按内部 `stage` 汇总的 81 个键清单：

- `decode`（2）：`enabled`、`layout`
- `upsampling`（4）：`upsampling`、`converter`、`factor`、`designSpec`
- `staticLevel`（3）：`peakProtection`、`ceilingDb`、`normalization`
- `paDecomposition`（6）：`primaryAmbientAlgorithm`、`modelVersion`、`primaryImagePreservation`、`primaryImbalanceConstraint`、`primaryAmbientLearning`、`primaryStatisticalShrinkage`（标题「统计置信收缩」，`tier = .advanced`）
- `paRefinement`（2）：`next.confidenceProtectionEnabled`、`streamingAnalysis`
- `ambienceSend`（20）：`adaptiveAmbientBlend`、`effectiveMidSend`、`effectiveSideSend`、`next.midSend`、`next.sideSend`、`next.ambient`、`next.ambientAngle`、`next.diffusionAmount`、`experiments.parametricScene`、`bassMonoEnabled`、`bassMonoHz`、`sideMidCrossoverHz`、`hfSoftenFcHz`、`sideLowGainDb`、`sideMidGainDb`、`sideUpperMidGainDb`、`sideHighGainDb`、`naturalCrossfeedDb`、`naturalDelayMs`、`naturalCutoffHz`
- `frontAllocation`（12）：`sideAzimuthDeg`、`speakerRadiusMeters`、`sideDistanceFactor`、`distanceReferenceMeters`、`distanceRolloffFactor`、`sideElevationMeters`、`centerElevationMeters`、`centerDistanceFactor`、`next.independentCenter`、`next.centerAllocation`、`centerGain`、`sideGain`
- `roomAcoustics`（11）：`roomEnabledAcrossLayouts`、`next.room`、`erPreset`、`sideReverbBlend`、`centerReverbBlend`、`earlyLevelDb`、`lateLevelDb`、`lateRt60Seconds`、`lateDampingHz`、`next.lateEnabled`、`next.fdnEnabled`（`next.fdnEnabled` 提升为 `.advanced`）
- `binauralRender`（2）：`next.backend`（Build 94 重新加入，`stage: .binauralRender`，`tier: .simple`，可选 `HRTF HQ` / `PHASE`）、`customHRIR`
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
房间声学（Apple AVAudioEnvironmentNode 共享混响；分频镜像早反射点源 + 独立晚场 LateField；或 PHASE 下仅用 PHASE 自带房间）
  │
  ▼
双耳渲染（默认 AVAudioEnvironmentNode HRTF HQ；或本地实时实验 PHASE；自定义 HRIR/BRIR 固定头位卷积替代分支）
  │  ▲ 头动姿态只改 listener 朝向（或原生头追开关），不改声源世界坐标
  ▼
余量与后级（HRTF HQ：SpatialHeadroom 静态余量 → 可选 outputLimiter → 输出 DAC；
           PHASE：静态余量/音量经 PHASEListener.gain 衰减 → 系统默认输出设备，不挂 Jacket outputLimiter）
```

### 数值精度（Float64 内核 vs Float32 总线）

一句话结论：**Jacket 自写的核心 DSP 数学内核大多用 Swift `Double`（Float64），但跨模块总线与 AVAudio 节点连接几乎全部是 `Float32`（`.pcmFormatFloat32`）**，不能笼统宣称“空间链路全在 Float64”。完整的逐阶段证据表（含 `文件:行号`）见 [Report-kimi.md](Report-kimi.md) 的 Build 94 精度审计章节。

- **Double 内核**：Jacket 多相 FIR 系数与 `vDSP_dotprD` 卷积、P/A 时域窗、`FFTSetupD`/`vDSP_fft_zipD` 复 FFT、协方差/特征值/矩阵求逆/掩膜、M/S RBJ 滤波系数与 `z1/z2` 状态、Crossfeed 延迟线与状态、`LateField` Comb/Allpass 与 `DiffuseFDN` 延迟线/反馈/阻尼状态均为 `Double`。
- **唯一集中的干声 Double→Float32 落地**：`renderPass` 的 `emit` 先在 Double 域施加静态增益（`vDSP_vsmulD`），再 `vDSP_vdpsp` 写入 Float32 `AVAudioPCMBuffer`（`AudioPipeline.swift:519-567`）。
- **内部本身是 Float32 的环节**：5 个离线 P/A 的 OLA 重叠相加每帧先 `Float(...)` 再 `+=` 到 Float32 `primaryLeft/Right`（hop = n/4，稳态每样本 4 次浮点累加），环境残差 `ambient = left - primaryLeft` 也是 Float32 减法（例外：外部实时输入 `OnlinePrimaryAmbient` 的 OLA 累加器为 `[Double]`）；`WindowedPreparation` 跨窗合并、`ResidualRouting.route` 全部增益与加减、`SpatialScene.Mapper` 普通 `.diffuse` 的 `Diffuser` 递推与 `.quad` 缩放均在 Float32 中完成。M/S 零相位低通虽用 Double 状态，但正/反两遍各自写回 `Float(y)`，`.msThree` 每样本最多经过 6 次 Float32 写回。`ResidualRouting.allocate` 先 `cf = Float(d)` 写中置、再用 `Double(cf)` 减左右，保证折叠一致。晚场、Crossfeed 输出缓冲前各落一次 `Float(...)`。
- **舍入底噪量级**：Float32 单次最大半 ulp 约 `−144.5 dB`（相对满幅 binade），均匀量化噪声 RMS 约 **−149 ~ −155 dBFS**；对典型节目 RMS `−20 ~ −14 dBFS`，单次舍入 SNR 约 130–140 dB，即便 8–16 次非相关舍入功率叠加，SNR 仍在 **120 dB 以上**，远低于可闻门限。因此**无需为了音质把 AVAudio 总线或 OLA 改成全 Double**。

### 分源家族滤波与外置设备采样率策略（Build 96）

- **策略纯逻辑**：`Sources/JacketCore/UpsamplingDevicePolicy.swift`（只读 CoreAudio 查询，不修改硬件状态）+ `SampleRateFamilyPolicy.ClockFamily`（`.family44` / `.family48` / `.other`）。`RateMode` 三档：`familyFactor`（跟随源家族 2×/4× 或固定 96k 偏好）、`deviceMaxRate`（设备报告最高输入采样率，受 192k/384k 上限约束）、`deviceFamilyMaxRate`（同家族最高 4×/2×/1× 整数倍）。
- **内置端点 vs 外置设备**：`outputIsBuiltInLike = device.isBuiltInEndpoint || isBuiltInLikeDevice(name:uid:)`（External Headphones 耳机口属内置端点）。内置端点默认 `.familyFactor`，完整保留用户原有偏好；外置设备（如 USB DAC）按 `upsamplingRateMode` 记忆（按设备 UID 存储于 `dsp.upsamplingRateModeByDevice`）。
- **外置开空间强制最高 2×**：`spatialEnabled && !deviceIsBuiltInLike` 时无论 `RateMode` 是 `.deviceMaxRate` 还是 `.familyFactor`（含 `fixed96Active`、4× 偏好），目标率一律限制为最高 2× 家族目标（44.1k → 88.2k、48k → 96k；已高于 2× 目标的原生高解析源直通不升，目标不支持时回落同族 ≤2× 支持率）。关闭空间后自动恢复用户原倍率偏好。
- **内存护栏**：非空间纯立体声开升频走整曲 `AudioPipeline.prepare` Float32 缓冲，5 分钟曲在 192 kHz 下约 **439.5 MiB**、384 kHz 下约 **879 MiB**。`deviceMaxRateMemoryGuardEnabled`（默认 true，`dsp.deviceMaxRateMemGuard`）开启时 `ceiling = 192_000`，关闭时 `ceiling = 384_000`（对齐 `SpatialWAVExport` 384 kHz 上限）。
- **分家族滤波**：`perFamilyFilterEnabled`（默认 true，`dsp.perFamilyFilter`）开启时，`jacketFilterSpec(forSourceRate:targetRate:)` 按源采样率选 `designSpec44`（默认 Halfband 19k/120dB）或 `designSpec48`（默认 Halfband 19k/140dB），再经 `compatibleWithConversion(inputRate:outputRate:)`；`.other` 或关闭分家族时用统一 `designSpec`。参数目录 `SpatialDspHierarchy.parameterCatalog` 保持 **81 键** 不变（这些开关位于「升频与滤波」页，不进空间目录）。
- **Hog 时钟事实**：`OutputDeviceManager.configure` 在 `hogEnabled == false` 时直接返回、不改 DAC 物理时钟（例如默认输出 External Headphones 实测时钟为 44100 Hz）；此时即使 Jacket 内部目标率为 88.2k/96k/192k，AUHAL 输出端仍由引擎/Core Audio 转回设备当前时钟。只有开 Hog 且允许切钟（播放曲目中）时才调 `setNominalSampleRate` 锁到目标时钟。

- **内置端点（如 External Headphones）**：默认 `.familyFactor`，保留原有「源家族 2×/4× 或固定 96k」行为；非空间也可手动下拉切换其它策略。
- **外置设备（如 USB DAC）非空间默认**：默认 `.deviceMaxRate`（升到设备报告的最高输入采样率，尊重非空间场景的用户自主性，模式按设备 UID 记忆）。默认开启 `deviceMaxRateMemoryGuardEnabled`（192 kHz 整曲内存保护上限），用户可在同页一键关闭以解锁到设备绝对最高（硬钳 384 kHz，对齐导出上限）；也可下拉自由改选 `deviceFamilyMaxRate`（同家族最高 4×/2×/1× 整数倍）或 `familyFactor`（2×/4× / 固定 96k）。内存参考：5 分钟整曲 Float32 立体声在 192 kHz 下约 **439.5 MiB**、384 kHz 下约 **879 MiB**（非空间纯立体声开升频走整曲预渲染内存分配）。
- **外置设备开空间音频**：无论 `RateMode` 选哪项（含 `fixed96Active` 或 4× 偏好），目标率一律限制为**最高 2× 家族目标**（44.1k → 88.2k、48k → 96k；源本身已高于 2× 目标时按原生率直通不升，目标不被 DAC 支持时回落同族 ≤2× 的已支持率）。固定 96k 与倍率控件此时禁用并显示橙色原因；关掉空间音频后自动恢复用户原偏好。
- **线性相位、低前振铃与 18 kHz 原则（Halfband 非 2× 回退）**：统一由纯函数 `UpsamplingDevicePolicy.jacketKernelSpec` 决定，播放（`AudioPlayer.loadCurrent`）、离线 WAV 导出（`spatialExportSettings`）与「升频与滤波」页频响/抽头预览三处共用同一份核规格：
  - 目标为精确 2× 时保持 Halfband（44.1k 族 19k/120dB、48k 族 19k/140dB）；
  - 当基础滤波是 Halfband 而目标非 2×（如外置升满 192k、fixed96 或 4×）时，Halfband 结构上不能直接用，自动回退到 **Kaiser 18 kHz / 120 dB / 0.01 dB 严格线性相位多相**；
  - **用户自己选的非半带规格（Kaiser 等）参数完全保留不改**（非 2× 下 `compatibleWithConversion` 确保线性相位），不强行覆盖用户自填参数。
- **为什么回退选 Kaiser 18k/120dB（本机真实重采样实测）**：严格线性相位；0–18 kHz 最大偏差实测 **0.0000 dB**（17.5k、18k 均 +0.000 dB，18 kHz 以内完美）；Jacket 原生口径（真实插值脉冲主瓣 ±0.5 ms 外等长窗）前/后振铃能量比为 **−48.9 / −48.8 dB**（44.1k 源，优于 19k/120 的 −41.6/−41.1 dB、19k/140 的 −40.1/−39.6 dB 与 18k/150 的 −45.4/−45.7 dB）和 **−70.9 dB**（48k 源，优于 19k/140 的 −54.4 dB），远好于 Apple Mastering 的 −28.1 dB；同时抽头更少、群延迟更低（44.1k→192k 为 93 taps / 1.04 ms vs 19k/120 的 123 taps / 1.38 ms；48k→192k 为 69 taps / 0.71 ms），阻带仍有约 126 dB 抑制。代价恰为允许的 18 kHz 以上边缘让位：44.1k 源 19k −0.25 dB、20k −5.7 dB；48k 源 19k 仅 −0.04 dB、20k −0.99 dB。
- **Hog 锁钟事实**：未开 Hog 独占时 DAC 物理时钟保持当前值（例如 External Headphones 实测为 44.1 kHz），Jacket 内部目标率即便升到 192 kHz，引擎输出端仍会经 Core Audio 转回 DAC 当前时钟；只有开 Hog 且允许切钟（播放中）时 DAC 才真正锁到目标采样率。

### Hog 与输出时钟策略（Build 97 更新）

- **PHASE 自动旁路 Hog**：`isHogBypassedForPhase = spatialSettings.enabled && !previewingExport && spatialSettings.usesPhase`。`AudioPlayer.configureOutputDevice` 传 `hogEnabled: hogModeEnabled && !isHogBypassedForPhase`，非 Hog 分支同时 `releaseHog` 释放本进程已持有的独占；PHASE 引擎只读系统默认设备，因此进入 PHASE 时轮询等待「系统默认输出 == 所选设备」且「设备标称率 == 目标率」连续稳定后才排程（令牌 `phaseBackendTransitionToken` 防重入，`loadCurrent`/`stop` 递增令牌取消过期任务），避免释放 Hog 的异步默认切换导致 PHASE 串到扬声器或尾回调早触发；离开 PHASE 立即恢复用户 Hog 偏好并重排。
- **非 Hog 标称率同步**：`OutputDeviceManager.configure` 新增默认关闭参数 `syncNominalRateWithoutHog`（WebAudioBridge 与既有测试默认 `false` 不变）。`AudioPlayer.configureOutputDevice` 传 `true`，由纯函数 `UpsamplingDevicePolicy.nonHogNominalRateTarget` 决定（要求 `allowRateChange`、速率差 >1 Hz、`supports` 设备支持），写 `kAudioDevicePropertyNominalSampleRate` 并复用与 Hog 分支相同的 800 ms 异步时钟稳定等待；正在非独占播放中改偏好不改钟。
- **Hog 暂停自动释放状态机**：利用现有 0.1 s `tick()` 调 `updateHogPauseRelease()`（无额外定时器/Task 竞态），暂停时长达到 `UpsamplingDevicePolicy.hogPauseReleaseDelaySeconds`（1.5 s）且满足纯函数 `shouldReleaseHogOnPause` 全部条件才 `releaseIfOwned` 并置 `@Published hogReleasedOnPause = true`；恢复统一收口在 `togglePlay` 与 `schedule(autoplay:)` 前的保护函数：释放过时先 `engine.stop()` 强制非复用图重建，重取 Hog 并锁回 `playbackSampleRate`（带 settle）后再排 PCM，避免暂停期第三方改钟导致跑调或静默图。

### 升频位置（Build 94 实测结论摘要）

Build 94 **保持现状方案 A（先 SRC 到目标率 → 在目标率跑 `SpatialPreprocessor` → 在目标率跑 HRTF HQ）不改管线**。本地整曲播放（`AudioPipeline.prepare` 的 `renderPass` → `SpatialPreprocessor.process`，`AudioPipeline.swift:290-301`）与离线 WAV 导出（`SpatialWAVExport`）都是这个顺序；只有 Hog 独占且允许切钟时才改 DAC 物理时钟，否则由引擎/Core Audio 做输出端 SRC；实时外部输入不做整曲 FIR 升频，只跑 ±3000 ppm ASRC。

- **三种位置定义**：A = 现状（2× 率做 P/A 与 HRTF）；B1 = 源率做 P/A 与空间映射，把空间总线用 Jacket FIR 升到 2×，仍在 2× 跑 HRTF HQ；C = 源率做 P/A 与源率 HRTF，最后只升频双耳输出。
- **A vs B1 听感等价**：30 组真实曲（`HOLD-000/005/016/026/039/051` 等 6 个留出曲风层样本，48→96k 与 44.1→88.2k）双耳误差能量比中位 −59.05 ~ −105.49 dB，耳谱形状差中位 **0.000001–0.00004 dB**（最大 0.000108 dB），IACC 变化 ≤0.000002；±35°、0.5 Hz 正弦头动下耳谱差 ≤0.000075 dB。非经典 P/A 物理窗长不变，但每秒帧数与 FFT 点数翻倍，2× 率 P/A CPU 时间严格约为源率的 **2.01–2.06×**（经典 PCA 例外：固定 1024 窗，96k 下窗物理时长减半至 10.67 ms）。
- **B1 收益**：合并多声道一次并行总线 SRC（仅 11.7–15.5 ms；逐 mono 串行要 60–96 ms 会吃掉大部分收益）后，整曲空间预处理墙钟省 **45.7–57.7%**（26 s 省约 43–58%），分解期 STFT 工作集减半；离线全链含 HRTF 导出快约 34–44%。若未来落地 B1，优先在非流式整曲路径实现，并注意自定义 HRIR 采样率匹配（`<0.5 Hz`）与 `WindowedPreparation` 直接消费升频 PCM 的边界。
- **C 不推荐通用采用**：C−A 耳谱形状差中位 0.140–0.142 dB（48→96k）/ 0.261–0.262 dB（44.1→88.2k），根源是 Apple HRTF HQ 在源率与 2× 率的高频响应不同（44.1k 组 21–22 kHz 低 10.14–10.43 dB），且失去 2× HRTF 对半带镜像的二次压制；时变头动下 IACC 偏差涨到 0.00402–0.00526，并失去交换律一致性。
- 完整实验数据、首轮粗搜互相关混叠假峰修正说明与历史 v0.10.1 记录对照，见 [SRC.md](SRC.md) 末尾的 Build 94 增补节与 [Report-kimi.md](Report-kimi.md)。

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
| `streaming: Bool` | 流式分块分析开关（仅协方差模型下生效；PHASE 后端强制为 false，走整曲批次排程） |
| `separateTail: Bool` | 是否独立生成晚场尾音（`usesCalibratedRoom && next.lateEnabled`，PHASE 下 `usesCalibratedRoom` 为 false 故自动为 false） |
| `fdnEnabled: Bool` | 八向 FDN 晚场开关（`tail && next.fdnEnabled`，PHASE 下自动为 false） |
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

### PHASE 下的房间映射（Build 94）

PHASE 后端不使用上述两个 Jacket 房间引擎的输出路径，而是把房间参数映射到 **PHASE 自带空间混响**：房间只挂在**前方点声源**上（环境总线本身已是扩散残差床），`sendLevel` 直接取线性 `sideReverbBlend`（0–1，无旧版 dB 二次相乘），`earlyReflections` 与 `lateReverb` 两个 entry 共用该线性发送量，`next.lateEnabled` 决定是否加 `.lateReverb` flag，`erPreset` 映射 `PHASEReverbPreset`（如 `plate` → `.mediumChamber`）。因为 `usesCalibratedRoom` 与 `usesAppleRoomControls` 在 `usesPhase` 时均为 false，`separateTail` 与 `fdnEnabled` 自动为 false，不生成 Jacket `LateField`/`lateBed` 或离线早反射路径。UI 与 `inspect` 只保留 4 个生效房间键：`roomEnabledAcrossLayouts`、`erPreset`、`sideReverbBlend`、`next.lateEnabled`；其余 7 个房间键在 `inspect` 给出未生效原因。点源 `rolloffFactor = 0`（`distanceReferenceMeters`、`distanceRolloffFactor` 不读取），`st.normalize = false`。

## 6. 已删除模块、文件与保留项核对

### 已删除文件与导出清单

以下文件已删除，不再是现存源码文件（也不得作为现存依赖引用）：

- `Sources/JacketCore/FrontPanner.swift`（五方向布局）
- `Sources/JacketCore/SpatialStateSpaceModel.swift`（E7 `stateSpacePrior`）
- `Sources/JacketCore/AdaptiveDiffusion.swift`（自适应/分频扩散路由 `.multiband`）
- `Sources/JacketCore/PosteriorPrimaryAmbientProcessor.swift`（E4 后验 Wiener）
- `Sources/JacketCore/LateSendBudget.swift`（中低频避让 `lateSendBudgetEnabled`）
- `Sources/JacketCore/SpatialContinuitySupport.swift`（E3 精修连续性）
- Music Understanding 链路文件（`MusicGuidance.swift`、`MusicPriorPersistence.swift`、`Sources/JacketAnalyzer/Analysis.swift` 及对应逻辑；纯 DSP `route` 独立保留在新增的 `ResidualRouting.swift`）
- `Sources/JacketResearch/Refine.cpp`、`Refine.inc` 与 `jacketRefine*` / 旧 C++ `jacketAllocateCenter` 导出；多分辨率 `MultiResolutionAnalysis`
- 旧测试与预设：`Tests/RefinementLab`、`Tests/JacketTests/DiffusionChecks.swift`、`SeparationChecks.swift`、`RefinementChecks.swift`（含 CLI 入口）、`Tests/Portable/LateSendBudgetChecks.swift`、`Jacket-F-Focus.json`、`Experiments/013a` / `013b` / `013d` 预设目录（现预设候选 22 个 JSON，`--combination-gate` 断言 `>= 20`）。

**Build 93 曾删除、Build 94 重新加入的文件**：`Sources/JacketCore/PhaseTransport.swift`（Build 94 重新加入的重写实时传输层，仅本地非手动渲染播放：内部为 `@MainActor final class PhaseTransport`，通过 `SpatialRenderer` 在非手动渲染、非外部实时输入且 `currentSettings.usesPhase` 时创建；离线手动渲染绝不创建）。Build 93 时“旧实现因无离线接口、假分数未标注、双重衰减与劫持输出而删除”的说明仅对应历史节点，Build 94 现状见 [Release-0.18.1.md](Release-0.18.1.md) 与 [Report-kimi.md](Report-kimi.md) 增补章节。

### 仍保留但易被误判的功能

- **本机偏航方向校准**：`NextOptions` 内私有存储 `cameraYawOverride` / `motionYawOverride`，公开访问器 `yawOverride(for:)`，目录键 `yawOverride`。校准 UI 与 `HeadYawCalibration` 实际读取它，把不同传感器的旋转正负方向映射到 Jacket 世界坐标。字段、校准按钮与 JSON 编解码均保留，不是死调试开关。
- **`stereoBed` 测量连接**：`SpatialRenderer` 内部 `stereoBed: Bool` 与 `bedPlayer.sourceMode = .ambienceBed` 链接到 `environment`，仅供离线参考核 `bedFromL`/`bedFromR`、参考耳谱与去相关行做立体声→HRTF 测量；不存在 `SpatialLayout.ambienceBed` 用户布局。`SpatialCalibration` 的 `three3` 映射到 LCR 3 总线，`SpatialAudit.fiveDirectionEnergy` 只是模拟诊断字段。
- **`SpatialParameterPredictor`**：离线空间参数寻优预测器，与已删的 Music Understanding 乐器引导无关，完整保留。

## 7. 静态参数体检与寻优一致性

`SpatialPresetLinter.check(...)` 不渲染音频即可给出结构化 `SpatialStaticCheck` 列表（`.pass` / `.info` / `.warning` / `.error`），供「声音主页」静态健康条、「空间调校」面板内警告与一键修复、「探针与评测 → 体检与对比」三处共用。

0.18.1 规则变化：

- 删除 `lcr-needs-nmf` 规则与「LCR 自动开 NMF」修复逻辑；`phase-overrides` 强制改参规则在 Build 93 删除且 **Build 94 也没有恢复**（PHASE 不再强制覆盖 v1 分解或 `.points` 路由，无 `phase-overrides` 规则；作为替代，Build 94 linter 新增 `.info` 级 `phase-realtime-output` 提示实时后端边界，不引入 `.error`，PHASE 干声提示看 `sideReverbBlend <= 0`）。
- `room-engine-fallback` 只在非 PHASE 下且 `next.room == .calibrated && effectiveRoomEngine == .apple` 时提示（非 `.adaptive` / `.directStereo` 布局下的引擎回退），不再为已删的 Jacket 内嵌或 `rays` 引擎误报。
- Apple 下 `lateRt60Seconds` / `lateDampingHz` / `earlyLevelDb` 的 `inactiveReasons` 写明 Apple 工厂预设不读取它们；`SpatialOptimizer` 对应基因 `isActive` 与 `inactiveReasons` 完全一致（`--spatial-lab-core` 断言活跃基因在 `inspect` 中无 `inactiveReason`）。
- `repairCommonTraps` 只做非破坏性修复：恢复非零 P/A 总发送、在 `primaryImagePreservation = 1` 锁死耦合旋钮时降到安全值并 `normalize()`；**不改动 `peakProtection`**（纯线性输出是有意选择，余量交由 Jacket 之后的 Core Audio 数字衰减承担）。

## 8. 设置信息架构与三层视图

设置外壳 `SettingsNavItem.all` 按 4 组 11 项组织（导航页 ID）：

| 分组 | 页面（导航 ID） | 作用 | 兼容的旧导航 ID |
| --- | --- | --- | --- |
| 聆听 | 声音主页 `home` | 4 张一键听感目标卡、5 个宏观旋钮、无编号实时链路透视、静态健康提示 | — |
| 聆听 | 参数预设 `presets` | 8 个内置精选预设（2 EXT + 2 FID + 2 CTR + 1 CIN 影音沉浸 + 1 OUT 极限外化，分类徽标颜色区分，全部统一 2× 与分家族滤波）、载入草稿、导出 JSON 与我的预设库 | `presets` |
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
- **简洁层**：显示核心控制卡，不显示一堆灰掉的无关滑块。「头动追踪」简洁卡直接包含姿态模式、`trackerSource` 下拉与「头动追踪灵敏度（偏航增益 0.2×–3.0×）」滑块，并注明手动来源生效、Apple 系统托管头追由原生处理；「双耳渲染」简洁卡（菜单 0）含 `next.backend` 选择器（默认 HRTF HQ，可选 PHASE）与自定义 HRIR 控件，选 PHASE 时显示橙色「离线导出用 HRTF HQ」徽章与代理/限幅说明；「房间声学」简洁卡在非 PHASE 下提供房间引擎与房间开关（标签按引擎切换为「启用 Apple Reverb」或「晚混响开关」），在 PHASE 下只显示 4 个生效控件（`roomSimpleCard` 与进阶/专家 `stageKeys(.roomAcoustics)` 一致）。
- **进阶层 / 专家层**：在当前菜单内展示默认展开、无编号徽章的模块卡（标题 + 状态胶囊 + `summary` + `flow`）与对应 `parameterControl` 控件；未生效参数显示 `inactiveReasons` 原因与可行的满足建议。`next.fdnEnabled` 与 `sensitivity`（目录项）位于进阶层（简洁卡显式提供的灵敏度控件同样可用）；相干中置比例 `next.centerAllocation` 开启时默认 0.35（功能开关本身默认关闭，界面文案统一为「纯 DSP 相干中置」；L/C/R 在现有默认预设中由 `CTR-1`/`CTR-2` 两个专项预设开启并按实测甜区设置）。评测目标 `SpatialLabGoal` 共 4 个：`externalization`（外部化 · 宽场高分离）、`fidelity`（算法与保真最优）、`balanced`（均衡日常聆听）、`centerLock`（中心结像稳定，搜索命中后路由到「探针与评测 → 体检与对比」目标视角）。体检指标在 `SpatialMetricVector` 新增 `centerOffsetDeg`（静态中心偏角）、`centerSignedOffsetDeg`、`staticWorldLockRmsDeg`（头位 -30°…+30° 世界锁定误差 RMS）、`headDriftRmsDeg` / `headDriftP95Deg`（动态转头声像漂移 RMS/P95，模拟真实追踪滤波链 + 逐块 listener yaw 离线 HRTF 渲染）、`centerWidthNarrowDb` 与 `sideMidVsRefDb`（Side/Mid 相对参考的宽度变化），由 `CenterLockProbe.swift` 测量并在「并排指标对比 → 中心结像与头动稳定类」分组显示。`outputLimiter` 实体开关在「输出与电平」`levelsCard`（锚点 `param:outputLimiter`）。
- **共享草稿模型**：`SpatialDraftStore` 由设置外壳持有，跨「空间调校」「双耳与头动」与预设/探针页存活。底部草稿栏标明本次应用属于 `.live`（实时参数立即生效）/ `.graph`（复用已准备 PCM 重连渲染器）/ `.audio`（重新准备当前曲目，保留进度与暂停状态），并提供「撤销」「应用更改（⌘↩）」。头动校准按钮直接作用于 `player` 与渲染器并只把校准字段同步回草稿，不覆盖其它未应用草稿字段；探针寻优候选只「写入空间草稿」，确认应用后才影响播放。`isGlobalDSP` 的升频/电平参数直接写 `player` 全局偏好并标注「全局」。设置窗口支持自由缩放与布局自适配。

### 全文搜索与锚点跳转

`SettingsSearchEngine` 索引 11 个导航页名称与关键词、探针中心功能落点（含 `lab:goal:centerLock` 直达体检目标视角）、声音主页目标卡与宏观旋钮，以及全部 **81 个**目录参数（匹配通俗中文名、英文/技术名、效果说明与关键词，词间 AND、大小写不敏感）。搜索 `PHASE` 或「双耳渲染后端」会路由到 `binaural` 页简洁层菜单 0 的 `param:next.backend` 锚点。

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

- `Sources/JacketCore/SpatialDspHierarchy.swift`：11 个内部阶段诊断 `inspect`、81 键 `parameterCatalog`、静态体检规则；
- `Sources/JacketCore/ResidualRouting.swift`：纯 DSP `ResidualRouting.route` 残差路由与 `ResidualRouting.allocate` 相干中置（含 `CenterState` / `Sender`）；
- `Sources/JacketCore/SpatialSettings.swift` / `AppleSpatialOptions.swift`：`SpatialSettings`、`SpatialPrepConfig`、3 个 `AmbientRoute`、4 个 `SpatialLayout`、2 个 `RoomEngine`、`SpatialBackend`（`HRTF HQ` / `PHASE`）与本机偏航校准字段；
- `Sources/JacketCore/SpatialPreprocessor.swift` / `WindowedPreparation.swift`：离线整曲/分块准备，按 `route → late.fill → allocate → Mapper/scene.fill` 顺序调用；
- `Sources/JacketCore/SpatialRoomProcessor.swift` / `SpatialRenderer.swift`：分频镜像 `LateField` 晚场、Apple 共享混响与 EQ+mixer 镜像点源连接；`SpatialRenderer` 同时负责在本地非手动渲染且 `usesPhase` 时创建与排程 `PhaseTransport`，seek 时切窗口切片并重建新实例；
- `Sources/JacketCore/PhaseTransport.swift`：Build 94 重写的 PHASE 实时传输层（点源/4ch 环境床 PushStream、PHASE 自带混响、四元数头位映射、`lastRenderTime` 与暂停样本扣减时钟、0.05 s 尾静音 buffer 单次完成回调）；
- `Sources/JacketCore/SpatialMacroControls.swift`：5 个宏观旋钮映射；`SettingsNavigationCore.swift`：页面模型与全文搜索；
- `Sources/Jacket/SpatialSettingsView.swift`：`SpatialStudioScope`（`spatialMain` / `binauralHead`）、菜单式 `SpatialStudioView` 与 81 case `parameterControl`；`SettingsView.swift`、`SoundHomeView.swift`（无编号链路图）、`BasicSettingsView.swift`（`levelsCard` 内 `outputLimiter`）、`SnapshotRenderer.swift`（离屏快照与 resize 自检）。
