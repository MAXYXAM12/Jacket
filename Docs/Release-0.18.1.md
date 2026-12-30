# Jacket 0.18.1（Build 97，`kimi` 分支）

> **当前最新交付版本：Build 97 —— 请先阅读下方「Build 97 增补说明」「Build 96 增补说明」「Build 95 增补说明」与「Build 94 增补说明」**。下文主体保留 Build 93 的里程碑记录，与当前版本不一致之处已在顶部增补和各节口径注记中说明。

## Build 97 增补说明（当前最新交付口径，版本 `0.18.1 (97)`）

- **版本与边界**：`CFBundleShortVersionString = 0.18.1`，`CFBundleVersion = 97`；只推 `kimi`、不发 GitHub Release、不推 `main`、不打 tag，推送后取消触发的远端 CI。
- **内置精选扩为 8 个（原 6 个 JSON 零改动）**：
  - 新增 `CIN-1 · 极端沉浸影院`（影音沉浸徽标）：Wiener P2（收缩 0.22）+ `.diffuse` E6（±65°/±128° 四点位、扩散度 0.95）+ Mid 0.42/Side 1.00 发送 + L/C/R 0.26 对白锚定；8 向 FDN 中厅晚场（`mediumHall` 1.75、FDN 设计低频 RT60 1.26 s、3.4 kHz 阻尼、晚场 −13 dB）；默认开分块流式渐进起播与 0.98× 头追。留出集外部化维度分 **92.8**（EXT-1 为 71.1）、`wrapAroundFraction` **0.710**、人声偏角 **+0.25°**、频谱误差 **1.39 dB**，低频 125 Hz RT60 实测 **1.26 s**。
  - 新增 `OUT-1 · 低频极限外化`（极限外化徽标）：Wiener P2（收缩 0.22）+ `.points` ±115° + 前角 ±58°、Mid 0.45/Side 1.00，关 L/C/R；8 向 FDN（`mediumRoom`、设计 RT60 0.70 s、1.5 kHz 阻尼、晚场 −9 dB）+ 距离滚降比（半径 2.2 m/参考 1.0 m/滚降 1.7）突出低频房间场；1.0× 世界锁定头追。留出集外部化维度分 **98.1**、`wrap` **0.925**，单声道低频晚场 IACC **0.867**（对照 0.998）、晚/直达 **+2.0 dB**，音乐 LF 量感均值 **−0.05 dB**、单声道折叠最低 **−1.1 dB**；代价是耳谱误差约 **2.46 dB** 与原始输出响度较低（需调大音量）。
  - 选参仅在 Dev 池（122 组外化 + 100 组影院去重候选，共 222 组）上进行；冻结后在完全不相交的 19 首留出曲目（6 曲风层、随机头位）与留出集人声上一次性验证，48k 与真实重采样 2× 96k 下 8 个预设安全门全过。
- **长片流媒体验证**：`CIN-1` `PlaybackPlan` `streaming=true`/`canAppend=true`，60 秒曲库片段 2× 96k 下首块 **0.53 s** 就绪（整曲 2.54 s），分块与整曲最终双耳渲染 SNR **42.32 dB**、0 非有限样本；如实说明渐进分块总 CPU 墙钟更高（该样本 6.27 s vs 2.54 s）。
- **PHASE 自动旁路 Hog（修复实测串音到扬声器问题）**：实测证明 PHASE `PHASEEngine` 无输出设备选择 API、只绑定系统默认输出，而 macOS 对设备取 Hog 后 ~150 ms 内把系统默认切到非独占设备（Jacket AUHAL 因显式设 `CurrentDevice` 不受影响，故 HRTF HQ 正常）。Build 97 起 PHASE 模式自动旁路/释放 Hog、保留用户偏好，进入 PHASE 时条件等待系统默认与设备标称率稳定后再排程，离开 PHASE 自动重取 Hog。BlackHole 产品链路实测：PHASE 初始播放与 HRTF HQ ↔ PHASE 热切换全程扬声器 `self=0`（不串扬声器）、Hog owner 按后端正确切换、输出精确 1000.00 Hz。
- **非 Hog 自动同步 MIDI/设备采样率**：本地播放曲目/目标率改变且允许切钟时，即使 Hog 关闭也写入 `kAudioDevicePropertyNominalSampleRate`（仅设备支持速率）。BlackHole 实测在 `hogOwner = -1` 下自动从 48k 切到 **88.2k → 96k → 44.1k**，测试音全程 **1000.00 Hz** 不变调。
- **Hog 暂停 1.5 秒自动释放与恢复**：新增默认开启的 `hogPauseAutoReleaseEnabled`（「输出与电平」页开关）与 `hogStatusSummary` 状态显示，延迟常量 1.5 s（`UpsamplingDevicePolicy.hogPauseReleaseDelaySeconds`）。BlackHole 实测：暂停 0.9 s 仍独占、2.1 s 释放（owner `-1`）；释放期间模拟第三方把时钟改为 48 kHz 后，恢复播放自动重新独占、时钟锁回 **88.2 kHz**、输出 **1000.00 Hz** 正常；快速暂停 0.4 s 恢复不释放、开关关闭不释放、`stop()` 正常释放。
- **参数目录**：保持 **81 键** 不变；`Resources/Presets/README.md`（随包 App 与 DMG `精选预设/预设说明.md`）已扩为 8 个完整说明与实测表。

## Build 96 增补说明（历史口径，版本 `0.18.1 (96)`）

- **版本号**：`CFBundleShortVersionString = 0.18.1`，`CFBundleVersion = 96`。发布边界不变：只推 `kimi` 分支并在本地构建 DMG，不发 GitHub Release、不推 `main`、不打 tag；push 后取消触发的远端 CI。
- **6 个内置预设全部配套 Jacket 2×**：EXT-1/2（原本已 2×）、FID-1/2、CTR-1/2 统一为 `upsampling = true`、`factor = 2`、`converter = "jacket"`，后端均为 `HRTF HQ`（实测 HRTF HQ 在 2× 下 16/18/19/20 kHz 多保留 +0.64/+1.60/+2.29/+3.06 dB）。应用 2×/4× 预设时自动把本设备「优先固定 96k」置为 `false`，避免劫持预设倍率。
- **分源时钟家族独立滤波**：「升频与滤波」页新增「按源时钟家族分别配置滤波（44.1k / 48k 独立）」开关（默认开启），可分别编辑与预览两个家族的滤波规格并一键恢复实测默认——44.1k 族 Halfband 19kHz/120dB（65 taps / 0.726 ms，20k 仅 −0.024 dB，避免 A140 的 91 taps 膨胀），48k 族 Halfband 19kHz/140dB（65 taps / 0.667 ms，21k −0.001 dB、主瓣外振铃 −84.4 dB）。预设 JSON 用可选 `filter44k`/`filter48k` 字段携带这两份规格，应用预设自动开启分家族，旧无字段预设保持统一 `filter`。
**外置设备采样率策略与滤波原则**：

- **内置端点（如 External Headphones）**：默认 `.familyFactor`，保留原有「源家族 2×/4× 或固定 96k」行为；非空间也可手动下拉切换其它策略。
- **外置设备（如 USB DAC）非空间默认**：默认 `.deviceMaxRate`（升到设备报告的最高输入采样率，尊重非空间场景的用户自主性，模式按设备 UID 记忆）。默认开启 `deviceMaxRateMemoryGuardEnabled`（192 kHz 整曲内存保护上限），用户可在同页一键关闭以解锁到设备绝对最高（硬钳 384 kHz，对齐导出上限）；也可下拉自由改选 `deviceFamilyMaxRate`（同家族最高 4×/2×/1× 整数倍）或 `familyFactor`（2×/4× / 固定 96k）。内存参考：5 分钟整曲 Float32 立体声在 192 kHz 下约 **439.5 MiB**、384 kHz 下约 **879 MiB**（非空间纯立体声开升频走整曲预渲染内存分配）。
- **外置设备开空间音频**：无论 `RateMode` 选哪项（含 `fixed96Active` 或 4× 偏好），目标率一律限制为**最高 2× 家族目标**（44.1k → 88.2k、48k → 96k；源本身已高于 2× 目标时按原生率直通不升，目标不被 DAC 支持时回落同族 ≤2× 的已支持率）。固定 96k 与倍率控件此时禁用并显示橙色原因；关掉空间音频后自动恢复用户原偏好。
- **线性相位、低前振铃与 18 kHz 原则（Halfband 非 2× 回退）**：统一由纯函数 `UpsamplingDevicePolicy.jacketKernelSpec` 决定，播放（`AudioPlayer.loadCurrent`）、离线 WAV 导出（`spatialExportSettings`）与「升频与滤波」页频响/抽头预览三处共用同一份核规格：
  - 目标为精确 2× 时保持 Halfband（44.1k 族 19k/120dB、48k 族 19k/140dB）；
  - 当基础滤波是 Halfband 而目标非 2×（如外置升满 192k、fixed96 或 4×）时，Halfband 结构上不能直接用，自动回退到 **Kaiser 18 kHz / 120 dB / 0.01 dB 严格线性相位多相**；
  - **用户自己选的非半带规格（Kaiser 等）参数完全保留不改**（非 2× 下 `compatibleWithConversion` 确保线性相位），不强行覆盖用户自填参数。
- **为什么回退选 Kaiser 18k/120dB（本机真实重采样实测）**：严格线性相位；0–18 kHz 最大偏差实测 **0.0000 dB**（17.5k、18k 均 +0.000 dB，18 kHz 以内完美）；Jacket 原生口径（真实插值脉冲主瓣 ±0.5 ms 外等长窗）前/后振铃能量比为 **−48.9 / −48.8 dB**（44.1k 源，优于 19k/120 的 −41.6/−41.1 dB、19k/140 的 −40.1/−39.6 dB 与 18k/150 的 −45.4/−45.7 dB）和 **−70.9 dB**（48k 源，优于 19k/140 的 −54.4 dB），远好于 Apple Mastering 的 −28.1 dB；同时抽头更少、群延迟更低（44.1k→192k 为 93 taps / 1.04 ms vs 19k/120 的 123 taps / 1.38 ms；48k→192k 为 69 taps / 0.71 ms），阻带仍有约 126 dB 抑制。代价恰为允许的 18 kHz 以上边缘让位：44.1k 源 19k −0.25 dB、20k −5.7 dB；48k 源 19k 仅 −0.04 dB、20k −0.99 dB。
- **Hog 锁钟事实**：未开 Hog 独占时 DAC 物理时钟保持当前值（例如 External Headphones 实测为 44.1 kHz），Jacket 内部目标率即便升到 192 kHz，引擎输出端仍会经 Core Audio 转回 DAC 当前时钟；只有开 Hog 且允许切钟（播放中）时 DAC 才真正锁到目标采样率。

- **2× 对预设影响的实测结论**：6 个预设开 2× 后全部通过安全门、无非有限样本；EXT/FID/CTR 综合总分均上升（EXT-1 64.62→65.41、EXT-2 69.84→71.50、FID-1 64.94→68.23、FID-2 68.20→68.90、CTR-1 76.03→77.00、CTR-2 78.74→79.55）。FID-1 经典 PCA 固定 1024 窗在 96k 下物理窗长减半（21.33→10.67 ms），表现为分离度/SI-SDR 提升（mean Si-SDR 9.26→10.61 dB）而音色分微降（84.66→84.17）、频谱误差微升（0.976→1.054 dB）。CTR 在 2× 下人声偏移仍 ≤0.37°、转头漂移 3.4–3.7°。
- **非空间自主与线性相位原则**：按用户拍板，非空间场景尊重用户调参自主权（外置默认 `.deviceMaxRate` 升满设备支持率，参数全部开放可调；要升回 2× 或同家族最高整数倍可自行下拉切换）。非 2× 坚持线性相位、低前振铃、18 kHz 内完美：Halfband 遇非 2× 自动回退到 Kaiser 18k/120dB（0–18k 偏差 0.0000 dB，±0.5ms 外前/后振铃 −48.9 dB @44.1k、−70.9 dB @48k，抽头与群延迟比 19k Kaiser 更少更短）。详细数据见 [Report-kimi.md](Report-kimi.md) Build 96 章节。
- **参数目录**：保持 **81 键** 不变（新策略开关位于「升频与滤波」全局页，不进空间目录）。

## Build 95 增补说明（历史口径，版本 `0.18.1 (95)`）

- **版本号**：`CFBundleShortVersionString = 0.18.1`，`CFBundleVersion = 95`。发布边界不变：只推 `kimi` 分支并在本地构建 DMG，不发 GitHub Release、不推 `main`、不打 tag；本次 push 触发的远端 CI 在推送后立即取消。
- **内置精选预设现为 6 个**（保留原 `EXT-1`、`EXT-2`、`FID-1`、`FID-2` 4 个，另新增 2 个中心结像稳定专项预设 `CTR-1`、`CTR-2`；6 个后端均为 `"HRTF HQ"`，均 `adaptive`、纯线性输出）。原 4 个中按用户要求调整两款外部化预设的头动默认值：
  - `EXT-1.json`、`EXT-2.json`：`trackingEnabled` 改为 **`true`**（默认开启头动追踪），`sensitivity` 改为 **`2`**（灵敏度 2×），`manualYawEnabled` 保持 `false`，追踪来源沿用 `visionCamera`（摄像头人脸追踪；系统弹权限需允许，也可在「双耳与头动 → 头动追踪」切换来源）。
  - `FID-1.json`、`FID-2.json`：完全未改（保持 `trackingEnabled = false`、固定正前保真）。
- **新增 `CTR-1 · 人声钉心` 与 `CTR-2 · 稳心宽场`**：均开启纯 DSP 相干中置 L/C/R（`lcrAmount` 0.22 / 0.26）并默认开启头动追踪（`sensitivity` 0.99 / 0.98，配 `smoothing = 0.85`、`oneEuroMinCutoff = 7.0`、`predictionMS = 35` 低延迟滤波链，32/60/100 Hz 传感器速率下都稳定）。CTR-1 干房低染色（留出体检偏角 0.189°、静态世界锁定 2.52°、动态转头漂移 4.70°，`centerLock` 得分 73.26）；CTR-2 用 `sideSend = 1.0` 高侧向发送 + 轻 `smallRoom` 晚混响补宽度与外化（偏角 0.128°、锁定 1.81°、漂移 4.59°，晚场 IACC 0.431，`centerWidthNarrowDb` 仅 0.46 dB，`centerLock` 得分 75.96）。选参仅用 Dev 12 首人声曲（>350 组候选），参数冻结后在完全独立的 12 首 Holdout 人声曲上一次性验证，未按留出结果回头改参。`BundledPresets` 新增「中心结像」分类与徽标色；预设门禁同步断言 6 个内置（EXT 2 + FID 2 + CTR 2）及 CTR 的 LCR/头动开启。
- **评价体系加强中心结像考量**：`SpatialLabGoal` 新增第 4 个目标 `centerLock`（界面标题「中心结像稳定」，权重侧重结像与稳定）；`SpatialMetricVector` 新增静态中心偏角、头位 -30°…+30° 世界锁定误差、动态转头漂移 RMS/P95 与宽度窄化指标（由新模块 `CenterLockProbe.swift` 经参考点源 ILD 曲线校准测角 + 逐块 listener yaw 离线 HRTF 渲染 + 真实追踪滤波链模拟实测）；`SpatialScoreCard` 的 `imaging`/`stability` 与外部化宽度保护纳入这些指标；体检并排对比新增「中心结像与头动稳定类」分组；统筹寻优新增 `next.centerAllocation` 连续基因与 `.centerLock` 专用 LCR 模板族。详细方法与边界见 [Report-kimi.md](Report-kimi.md)。
- **门禁与文档同步**：`--spatial-lab-core` 的内置预设门禁新增 EXT 头动开启 + `sensitivity == 2.0` 断言；`Resources/Presets/README.md`（随包内置到 App 与 DMG）已同步写明两款 EXT 与两款 FID 各自的头动默认策略。Build 94 的 PHASE 后端、升频位置与 Float64 精度结论在 Build 95 完全不变。

## Build 94 增补说明（PHASE 回归与精度调查口径，版本 `0.18.1 (94)`）

- **版本与发布边界**：`CFBundleShortVersionString` 保持 `0.18.1`，`CFBundleVersion` 从 `93` 升为 **`94`**（即 `0.18.1 (94)`）。分支仍为 `kimi`；与 Build 93 相同，**不发 GitHub Release、不推 `main`、不打 tag**。4 个内置精选预设（`EXT-1`、`EXT-2`、`FID-1`、`FID-2`）`next.backend` **全部保持 `"HRTF HQ"` 不变**（Build 95 再新增 `CTR-1`/`CTR-2` 共 6 个，也全部为 `HRTF HQ`）。
- **PHASE 做回，但不是恢复旧实现**：Build 93 的状态是「PHASE 删除、参数目录 80 键」；Build 94 将 PHASE 按真机实测重写为修正版实时实验传输层 `Sources/JacketCore/PhaseTransport.swift`（内部 `@MainActor final class PhaseTransport`），经 `SpatialRenderer` 接入本地实时播放。`SpatialBackend` 恢复 `hrtfHQ = "HRTF HQ"` 与 `phase = "PHASE"`，参数目录变为 **81 键**（新增唯一键 `next.backend`，`stage: .binauralRender`，`tier: .simple`），与 `parameterControl` 的 **81 个 case** 一一对应。
- **PHASE 关键边界（如实告知）**：
  - 仅用于本地实时播放的**虚拟双音箱（`directStereo`）**与**自适应空间增强（`adaptive`）**布局，输出到**系统默认输出设备**（不劫持默认输出、不改设备采样率/音量/Hog；Jacket AV 图保持静默作异常兜底回退）。
  - **离线 WAV 导出、离线探针与离线寻优统一用 `HRTF HQ` 实测**：选择或预设存储为 PHASE 时，离线评分 notes 明确追加「PHASE 为实时输出后端，离线双耳渲染与评分使用 HRTF HQ 代理（非 PHASE 实测分数）。」，UI 布局卡显示橙色「离线导出用 HRTF HQ」徽章。
  - **不挂 Jacket 后级限幅 `outputLimiter`**（`inspect` L10 有 inactiveReason，state 为 `.partial`）；静态余量与音量经 `PHASEListener.gain`（0–1，只衰减）施加，超 0 dBTP 数字余量由后级 Core Audio 数字衰减承担。
  - **房间只用 PHASE 自带空间混响**并只挂在前方点声源上，只读取 4 个参数：`roomEnabledAcrossLayouts`、`erPreset`、`sideReverbBlend`（线性 `sendLevel`，已修掉旧版双重衰减）、`next.lateEnabled`；其余 7 个房间参数在 `inspect` 给出未生效原因。
  - **不支持实时外部输入**（`LiveInputSession` 强制回退 `HRTF HQ`）与 **M/S 三路 / Crossfeed** 布局（自动回退 `HRTF HQ` 并在 `inspect` 写明原因）；自定义 HRIR 激活时替代双耳后端。点源 `rolloffFactor = 0`（不读取距离参考/衰减因子），`outputSpatializationMode = .alwaysUseBinaural`。
  - 暂停/继续用「引擎 `lastRenderTime` 减累计暂停样本」计算进度（暂停完全冻结）；seek 通过切片 PCM 重建新 `PhaseTransport` 实现（PushStream 本身不可回跳）；切换 HRTF HQ ↔ PHASE 触发重排（`SpatialPrepConfig` 不变时 `.graph` 复用 PCM，不同时 `.audio` 重新准备），绝不静默不生效。
- **Build 94 验证结果（全部真实跑过）**：
  - `swift build -c release` 通过（`BUILD_EXIT=0`）；24 项打包门禁 + 5 项 CI 套件（`--render-14 --directional-room --lcr --adaptive-dsp --stream-tests`）共 **29/29 PASS**；`Scripts/check-portable-development.sh` PASS；`package.sh --dmg` 两次均 `PACKAGE_EXIT=0`。
  - 新增离线契约测试 `PhaseBackendChecks.swift` 挂入 `--spatial-lab-core` 自动运行；手动真机测试 `--phase-e2e` 通过 CoreAudio Process Tap 抓取数字双耳 PCM：默认输出 `External Headphones (id=133, rate=44100.0)` 前后不变、测试后系统 `TapList` 为 0；0.65 s 播放 RMS 约 −9.93 dB；暂停 0.45 s `elapsed` 漂移 **0.0000 s**（尾音衰减后静默段 RMS **−72.76 dB**）；恢复 0.5 s 进度前进 0.499–0.522 s；seek 到 2.5 s 后 1200 Hz 功率约 0.0532 而 440/700 Hz 为 0.000000；自然播完回调恰好 1 次。`directStereo` PHASE RMS 约 −11.68 dB，相干 LCR PHASE RMS 约 −7.66~−7.71 dB。
  - 窗口自检 `JACKET_SETTINGS_RESIZE_SELFTEST`：`pass: true`、`windowResizableStyleMask: true`、最小内容尺寸 880×540、初始 1120×780、大尺寸 1360×900、39 次 25 Hz 通知风暴期间 `studioBodyEvalsDuringStorm = 0`。`codesign --verify --deep --strict` 通过，`Jacket` 与 `JacketAnalyzer` 链接 `PHASE.framework` 且不链接 `MusicUnderstanding.framework`，DMG 内 8 份预设 JSON 的 `backend` 全为 `"HRTF HQ"`。
- **PHASE 优势与边界一句话**：强在更低耳间串音、更低低/中频残余 IACC 和更大的远侧向 ILD（±90° 大 4–5 dB）；但在商业立体声母带高相关、P/A 环境残差低 −26~−40 dB 的现实下，同一组 P/A 总线喂入时与 HRTF HQ 的干声耳谱差只有 **0.48–0.50 dB**、IACC 差 **0.0004–0.0058**，**不会自动把窄声场变宽**。详细数据见 [Report-kimi.md](Report-kimi.md) 的 Build 94 增补报告。

---

> **以下为 Build 93 原始发布记录（历史节点）**。

> **Build 93 发布状态**：未发布 GitHub Release，本地验证版。版本 `0.18.1 (93)`，分支 `kimi`。Build 93 只在本地构建 DMG 并推送 `kimi` 分支，不发 GitHub Release，也不推送 `main`（Build 94 沿用同样的发布边界）。

Build 93 在 0.18.0（Build 92）基础上做一次彻底的实测收口：设置页改为菜单式单面板并彻底移除界面上的 L 编号；参数目录收敛到 80 键（Build 94 起为 **81 键**，重新加入 `next.backend`）；删除实测无独立收益的 Music Understanding 乐器引导、NMF/WPE 残差精修与 E3 连续性、E4/E7/多分辨率等低收益模块；独立中置改为纯 Swift 相干中置；房间引擎从 4 个收敛为 2 个；声场布局收敛为 4 个；Build 93 渲染后端只保留 `HRTF HQ`（移除 PHASE；Build 94 已以修正版实时实验后端做回 PHASE，默认仍为 `HRTF HQ`）；内置精选预设保持 4 个并按新实测配置交付。

### 配置兼容性立场

按用户要求，**本版本不再考虑与旧版本的配置兼容性**：

- 已删除的存储字段在 JSON 解码时直接忽略，或落到新默认值；相关键在重新编码/导出时不再写出。
- 已删除枚举值的旧 JSON 字符串通过安全解码回退到新默认值（例如已删环境路由、房间引擎、分解模型或布局枚举字符串回退到对应新默认值），不保证旧配置还原旧行为。
- 旧页面 ID 等纯导航别名仍由设置外壳归一化，但旧 DSP 字段与旧参数语义不再做迁移保留（`hfSoftenEnabled` / `LegacyCodingKeys` 旧迁移等已删）。

## 一、界面与交互改动

- **菜单式单面板切换**：「空间与测量」下两个调校页都改为顶部横向分段菜单（`.pickerStyle(.segmented)`），与「探针与评测」页顶部菜单完全同款样式与 padding：
  - 侧栏「空间调校」（`SpatialStudioScope.spatialMain`，导航页 ID `spatial`）顶部 4 个菜单：**分解与保护**、**环境发送**、**前方布局**、**房间声学**。一次只显示当前菜单面板，不再是一长串折叠卡。顶部工具行保留「启用空间音频」开关、实际信号链摘要与「简洁 / 进阶 / 专家」层级切换，底部共享草稿栏与「应用更改 / 撤销」逻辑保留。
  - 侧栏「双耳与头动」（`SpatialStudioScope.binauralHead`，导航页 ID `binaural`）顶部 2 个菜单：**双耳渲染**、**头动追踪**。同样一次只显示当前菜单面板，并与空间调校页共享空间草稿。
- **彻底移除界面 L 编号**：所有阶段编号徽章、跳转胶囊、卡片标题编号与「跳到层级」菜单字样全部移除；`SoundHomeView` 链路图也不再显示编号列，点击链路行直接跳到所属功能页。内部 `SpatialDspHierarchy.inspect` 的阶段枚举与 `code` 仅供探针/诊断报告和排序使用，不在上述 UI 渲染。
- **搜索与锚点联动**：侧栏全文搜索与 `param:` / `stage:` / `expert:` 等锚点跳转，会自动切到目标所属页面、所属菜单页签和能渲染该控件的最低层级，必要时滚动到对应行并高亮。切换菜单页签时滚动视图回顶；当前菜单只渲染一份面板，同一参数视图 ID 在同一时刻唯一。
- **头动灵敏度找回（简洁页直接可调）**：
  - 之前灵敏度只在进阶层出现，且当追踪来源为 Apple「系统托管」（`.system`）时被静态检查标为不生效（Apple 原生管线自管平滑、限位与预测），简洁层看不到。
  - 现在在「双耳与头动 → 头动追踪」**简洁卡直接提供** `trackerSource`（追踪来源）下拉与「头动追踪灵敏度（偏航增益）」滑块，范围 **0.2–3.0×**：`1.0×` 为原始跟随，`>1` 放大偏航响应，`<1` 缩小偏航响应。
  - 生效条件明确写在界面：手动来源（摄像头 / 耳机运动传感器的 Jacket 管线）下生效；Apple 系统托管头追下由系统原生处理，滑块不叠加。
  - 参数目录中 `sensitivity` 标题为「头动追踪灵敏度」，层级为 `tier = .advanced`（简洁卡显式承载该控件，进阶层也可通过目录控件调整）。
- **双耳后级限幅开关归位**：`outputLimiter` 移到「输出与电平」页（`BasicSettingsView` 的 `levelsCard` 数字电平与响度卡内），锚点 `param:outputLimiter` 直接落在该开关上，不再指向已删除的旧阶段卡片。搜索「限幅 / outputLimiter」直接路由到 `output` 页。
- **窗口缩放自适配保留**：设置窗口继续支持自由放大缩小，离屏快照与窗口 resize 自检覆盖该能力。

## 二、P/A、参数目录与功能精简

### 参数目录键数与控件 1:1（Build 93 为 80 键，Build 94 起为 81 键）

**口径提示**：Build 93 时 `parameterCatalog` 为 80 个唯一键、对应 80 个 case；**Build 94 起重新加入 `next.backend`（`.binauralRender` 组），参数目录为 81 个唯一键**，与 `SpatialSettingsView.parameterControl` 的 **81 个 case** 严格一一对应（Python 核对双向差集为空、无重复）。下表保留 Build 93 分布，其中 `.binauralRender` 组在 Build 94 为 2 键（`customHRIR`、`next.backend`），其余各组键数不变，合计 81。

| 内部阶段 `SpatialDspStageID` | 键数 | 参数键 |
| --- | ---: | --- |
| `.decode` | 2 | `enabled`、`layout` |
| `.upsampling` | 4 | `upsampling`、`converter`、`factor`、`designSpec` |
| `.staticLevel` | 3 | `peakProtection`、`ceilingDb`、`normalization` |
| `.paDecomposition` | 6 | `primaryAmbientAlgorithm`、`modelVersion`、`primaryImagePreservation`、`primaryImbalanceConstraint`、`primaryAmbientLearning`、`primaryStatisticalShrinkage` |
| `.paRefinement` | 2 | `next.confidenceProtectionEnabled`、`streamingAnalysis` |
| `.ambienceSend` | 20 | `adaptiveAmbientBlend`、`effectiveMidSend`、`effectiveSideSend`、`next.midSend`、`next.sideSend`、`next.ambient`、`next.ambientAngle`、`next.diffusionAmount`、`experiments.parametricScene`、`bassMonoEnabled`、`bassMonoHz`、`sideMidCrossoverHz`、`hfSoftenFcHz`、`sideLowGainDb`、`sideMidGainDb`、`sideUpperMidGainDb`、`sideHighGainDb`、`naturalCrossfeedDb`、`naturalDelayMs`、`naturalCutoffHz` |
| `.frontAllocation` | 12 | `sideAzimuthDeg`、`speakerRadiusMeters`、`sideDistanceFactor`、`distanceReferenceMeters`、`distanceRolloffFactor`、`sideElevationMeters`、`centerElevationMeters`、`centerDistanceFactor`、`next.independentCenter`、`next.centerAllocation`、`centerGain`、`sideGain` |
| `.roomAcoustics` | 11 | `roomEnabledAcrossLayouts`、`next.room`、`erPreset`、`sideReverbBlend`、`centerReverbBlend`、`earlyLevelDb`、`lateLevelDb`、`lateRt60Seconds`、`lateDampingHz`、`next.lateEnabled`、`next.fdnEnabled` |
| `.binauralRender` | 1 | `customHRIR` |
| `.headTracking` | 17 | `listeningPose`、`trackerSource`、`trackingEnabled`、`manualYawEnabled`、`manualYawDeg`、`sensitivity`、`maxYawDeg`、`smoothing`、`next.predictionMS`、`next.translation`、`oneEuroMinCutoff`、`oneEuroBeta`、`oneEuroDerivativeCutoff`、`pitchSign`、`rollSign`、`experiments.softYawLimit`、`yawOverride` |
| `.spatialOutput` | 2 | `outputLimiter`、`spatialHeadroom` |

UI 归属说明：`enabled` 在空间调校工具行；`layout` 在「前方布局」菜单拓扑卡；`upsampling` 组 4 键在「升频与滤波」页，`peakProtection` 组 3 键与 `spatialOutput` 组 2 键在「输出与电平」页；其余按所属菜单分组。非目录控件（如渐进起播开关、起播策略摘要、主声/环境独听选择器）仍在「分解与保护」面板内提供。

### 分解模型与已删假滑块/旧模块

- **分解选择**：简洁、进阶、专家三层均可选 5 种分解内核——协方差 v1、Wiener P2、APES、稳健 Wiener（`enhanced`）、经典 PCA（`classic`）。协方差模型对应的 `SpatialModelVersion` 只剩 3 个 case：`legacy`（v1，`spatial-stack-v1`）、`paramWiener`（P2，`pa-param-wiener-v1`）、`priorAPES`（APES），`selectable` 与 `known` 三者完全一致；APES 的 `localMixture` 已内化为私有静态方法。旧 E4 后验 Wiener 模型删除（`PosteriorPrimaryAmbientProcessor.swift` 删除）。
- **删除的假滑块与内部固定值**：`stabilizeCenter`（内部固定 `true`）、起音保护 `primaryTransientProtection`（固定 `0.65`）、低频保护 `primaryBassProtection`（固定 `0.6`）的用户存储字段与目录键全删，`SpatialPrepConfig` 给处理器传固定常量。方向聚焦类已失效旧滑块同样不再暴露；`primaryStatisticalShrinkage` 保留并改名 **「统计置信收缩」**，放在进阶层（`tier = .advanced`）。
- **其他已删旧模块/字段**：
  - 旧协方差 `stateSpacePrior`（E7，`SpatialStateSpaceModel.swift` 删除）、`multiResolution` 多分辨率（`MultiResolutionAnalysis` 删除）、`adaptiveDiffusion`（`AdaptiveDiffusion.swift` 删除）、`mastering`。
  - 旧 `speakerNatural` / `stereoMonitor` 布局、`CrossfeedParameters` / `legacyNaturalCrossfeed`。
  - `roomPreference` 统一为 `roomEnabledAcrossLayouts`（setter 同步写 `erEnabled` 与 `next.adaptiveRoom`）。
  - `hfSoftenEnabled` 与 `LegacyCodingKeys` 旧迁移、`next.fiveFront` / `fiveDirections` / `multiscale` / `spatialTarget` / `directionalSendTarget` / `spread*` 等死字段。`next.fiveFront` 等删除后，任何死字段都不再参与 DSP。
- **保留说明 `cameraYawOverride` / `motionYawOverride`（`yawOverride(for:)`）**：名字像调试 override，但代码核实为**活着的本机偏航方向校准**功能——校准 UI 与 `HeadYawCalibration` 实际读取，用于把摄像头 / 耳机运动传感器的正负旋转方向对齐到 Jacket 世界坐标（目录键 `yawOverride` 也保留）。因此保留字段、校准按钮与 JSON 编解码。实时外部输入仍走因果单窗 `OnlinePrimaryAmbient` v1 与 ±3000 ppm ASRC。

### Music Understanding 乐器引导与 NMF/WPE 精修整链删除

- **Music Understanding 乐器引导**：
  - 删除整条 `MusicGuidance` / `Analysis` / `MusicPriorPersistence` 链路、`AppleWorker.guidance` 与内存/磁盘曲线缓存、`PreparationWork` 音乐时间线状态与等待机制、`AudioPlayer` 分析任务状态、`WindowedPreparation` 与 `SpatialPreprocessor` / `AudioPipeline.prepare` 的音乐参数，以及 `JacketAnalyzer` 的 MusicUnderstanding 分析与链接。`otool -L` 验证 `JacketAnalyzer` **不链接** `MusicUnderstanding.framework`（`Scripts/package.sh` 也做同样断言）。
  - `MusicKit` 仅用于 Apple Music 曲库登录、目录与流媒体播放，与乐器分析无关；`AppleMusicRuntime` / `MusicCatalog` / `NativeMusicSearch` 不受影响。
  - 纯 DSP 残差路由保留在 `Sources/JacketCore/ResidualRouting.swift`（`route` 按有效 Mid/Side 发送缩放残差 `y` 后逐通道相减，即 `l = xL − ySentL`、`r = xR − ySentR`，概括写作 `front = x − sentResidual`）。`SpatialParameterPredictor` 完整保留——它是空间参数寻优预测器，与 Music Understanding 无关。
- **NMF / WPE 残差精修与 E3 连续性**：
  - 删除 `Refine.cpp`、`Refine.inc`、JacketResearch 的 `jacketRefine*` 与旧 C++ `jacketAllocateCenter` 导出、`RefinementMode`，以及 `refine` / `refinement` / `nmfEnabled` / `wpeEnabled` / `protectSustains`（含 `sustainProtectionEnabled`）/ `refineContinuity` / `crossWindowPriorBlend` 等存储与编码键。
  - 删除 `SpatialContinuitySupport.swift`、`Tests/RefinementLab`、旧精修实验预设 `Jacket-F-Focus.json`、`Experiments/013a` / `013b` / `013d` 旧预设目录。现仓库预设候选为 **22 个 JSON**，`--combination-gate` 断言候选数 `>= 20`。
  - 删除失效门禁 `DiffusionChecks.swift`、`SeparationChecks.swift`、`RefinementChecks.swift` 及其 CLI 入口；`Tests/Portable/LateSendBudgetChecks.swift` 也随房间附加开关一并删除。
  - 删除依据（0.18.0 实测延续结论）：WPE 与组合精修在协方差 v1、Wiener P2、APES 内核的真实曲库全链路评测中同时拉低物理保真分与外部化分；单独 NMF/EM 虽减少约 1 dB 干声→环境泄漏但多帧 EM 迭代慢数倍，且从未胜过关闭精修直通；Music Understanding 动态引导相对「静态等量缩减发送」核心耳谱/谱形/梳状差仅 0.000–0.003 dB 且区间基本跨 0。

### 环境路由 `AmbientRoute`（3 个）

只剩 `.quad`（四声道环境床）、`.points`（侧后独立点声源）、`.diffuse`（四向扩散），`selectableRoutes` 同为这三项。`NextOptions.ambient` 默认 `.quad`；P/A 自适应参考方案 `adaptiveReference` 中设为 `.points`（产品参考值）。`.bed` 与 `.multiband` 已彻底从枚举删除（不再是“隐藏但兼容保留”）：`.bed` 在正前 ±30° 与主声同位相加会把 P/A 抵消成近纯直通，`.multiband` 被 `.diffuse` + 参数映射支配。参数声源映射 `parametricScene` 只在 `.diffuse` 条件满足时生效。

### 声场布局 `SpatialLayout`（4 个）

只剩 4 个 case，`selectableModes` 同为这 4 个：`adaptive`（自适应空间增强 / P/A）、`directStereo`（虚拟双音箱）、`msThree`（M/S 三路，界面定位「强宽度」选项，`detail` 已写明侧向能量、耳谱、梳状与单声道折叠代价）、`crossfeed`（独立 Crossfeed，定位串音柔化）。删除：

- **五方向**：`FrontPanner.swift` 删除；`SpatialCalibration` 的 `three3` 映射到 LCR 3 总线；`SpatialRenderer` 无五总线路径；`SpatialAudit` 中的 `fiveDirectionEnergy` 仅为模拟诊断字段，不代表存在五方向布局。
- **独立「立体声环境床」布局 `ambienceBed`**：
  - 注意区分：`SpatialRenderer` 内部保留一个 `stereoBed: Bool` 的**测量专用**连接方式（`bedPlayer.sourceMode = .ambienceBed` 链接到 `environment`），仅供离线参考核 `bedFromL`/`bedFromR`、参考耳谱与去相关行测量立体声→HRTF 通道使用。
  - 它不是用户可选布局，也不存在 `SpatialLayout.ambienceBed`；布局选择器、旧 JSON 安全回退均不再提供该布局。

### 房间引擎 `RoomEngine`（2 个）与级联清理

- **只剩 2 个 case**：`apple = "Apple Reverb"`（**新默认值**，`NextOptions.room` 默认 `.apple`）与 `calibrated = "分频镜像 + Jacket 晚混响"`。删除 `jacket`（Jacket 内嵌 Schroeder ER+LR 房间）与 `rays`（镜像反射 + Apple Reverb 独立引擎）。
- **级联清理**：
  - `usesRays` 属性删除，镜像点声源只由 `usesCalibratedRoom` 驱动。
  - `SpatialRoomProcessor` 的 `FrontRoom`、`process` 静态入口、`State.process` 湿声混合、`earlyTapDelays` 全删；`State` 变为纯晚场延迟网络（`lateSample`），`LateField` 保留给分频镜像独立晚场。
  - `SpatialRoomProcessor.earlyTaps` 只在 `usesCalibratedRoom` 时返回一阶镜像路径（Apple 工厂 IR 不伪造 tap）；`measureLateDecay` 只对分频镜像独立晚场生效。Apple Reverb 下衰减预览界面改显示说明文字，不再显示“无法生成曲线”。
  - 删除 4 个附加开关：`jointRoomBudget`（联动湿声预算，`wetTrimDB` 删除）、`lateSendBudgetEnabled`（中低频避让，`LateSendBudget.swift` 删除）、`extraReflections`（二阶反射；分频镜像固定 6 条一阶镜像路径）、`staggeredReflections`（微时差错位；镜像左右严格对称）。
  - `next.fdnEnabled`（八向 FDN 晚混响）**保留并提升为进阶层**，是重点推荐的晚场增强。
  - `earlyDelayMs` 与房间 `transientProtection` 一并删除（它们只被已删的 Jacket 内嵌房间读取）；`earlyLevelDb` 保留，因为分频镜像 `DirectionalRoom.earlySend` 读取它。
- **布局回退**：`effectiveRoomEngine` 在非 `.adaptive` / `.directStereo` 布局（如 `.msThree`）下若 `next.room == .calibrated` 则回退 `.apple`，存储偏好保留；`.msThree` 本身 `supportsRoom` 允许房间入口，但走有效引擎回退规则。
- **房间卡片开关文案**：Apple 引擎下 `next.lateEnabled` 标签为「启用 Apple Reverb」（控制整个 Apple 湿声，关闭即无 Apple 混响发送）；分频镜像下为「晚混响开关」（只关独立晚场、保留镜像早反射）。
- **静态 linter / `inspect` / 寻优同步**：
  - `phase-overrides` 规则删除。
  - `room-engine-fallback` 只在 `next.room == .calibrated && effectiveRoomEngine == .apple` 时提示。
  - Apple 下 `lateRt60Seconds` / `lateDampingHz` / `earlyLevelDb` 的未生效原因明确写明 Apple 工厂预设不读取它们；`SpatialOptimizer` 对应基因 `isActive` 与这些 `inactiveReasons` 完全一致（`--spatial-lab-core` 断言活跃基因在 `inspect` 里无 `inactiveReason`）。

### 双耳后端（Build 93 只剩 HRTF HQ；Build 94 起为默认 HRTF HQ + 可选实验 PHASE）

- Build 93 时渲染后端只剩 **`HRTF HQ`**（Apple 高保真双耳），`next.backend` 只有 `.hrtfHQ` 一个枚举值且不在参数目录中。**Build 94 起 `SpatialBackend` 恢复 `hrtfHQ` 与 `phase` 两个值**，`next.backend` 重新加入目录（简洁层菜单 0 有后端选择器），默认 `HRTF HQ`。
- 原 `Apple Auto` 选择曾与 HRTF HQ 逐样本等价，仍不保留；PHASE 的历史删除依据与 Build 94 修正版做回说明见第六节。

## 三、纯 DSP 相干中置 LCR（重做）

此前 C++ `jacketAllocateCenter` 实测只是 NMF candidate 路由器的空壳，且流式 `Window.center` 在 overlap 混音中重复累加导致中置总线异常。现已改为 `Sources/JacketCore/ResidualRouting.swift` 中的纯 Swift 实现 `ResidualRouting.allocate`，不再调用任何 C++ 中置导出。

- **算法**：维护跨 span 连续的 40 ms 主声能量包络 `em` 与残差（侧向）能量包络 `es`（系数 `1 − exp(−1 / (rate × 0.04))`，首帧用当前 `m²` / `sd²` 初始化）。令中侧信号 `m = 0.5 × (l + r)`、`sd = 0.5 × (l − r)`，相干度 `coh = em / (em + es)`（分母极小时取 0），则：

  ```text
  d = m * centerAllocation * coh²
  center = d
  l' = l - d
  r' = r - d
  ```

  折叠严格闭合：`l' + center = l`、`r' + center = r`（实现中 `center` 与减法使用同一个 `Float` 量化的 `d`）。`allocate` 对中置样本直接覆写而非累加，流式 overlap 混音下中置总线由 `allocate` 写出；旧 `Window.center` 累加路径已删除。
- **生效条件 `usesIndependentCenter`**：

  ```text
  enabled && layout == .adaptive && adaptiveAmbientBlend > 0
    && primaryAmbientAlgorithm == .covarianceModel
    && next.independentCenter && next.centerAllocation > 0
  ```

  `SpatialPrepConfig.centerAllocation` 仅在上述条件成立时取 `next.centerAllocation`，否则为 `0`。
- **前端交互**：协方差 P/A 下「前方声像」在 `chooseFront(.center)` / `chooseFront(.pair)` 间切换独立中置与前方双音箱；中置分配比例 `next.centerAllocation` 默认 **0.5**。界面文案统一写 **“纯 DSP 相干中置”**，不再出现“NMF 无额外开销”之类矛盾描述。中置控件 `next.independentCenter` 与 `next.centerAllocation` 均保留在参数目录中（Build 93 为 80 键，Build 94 起为 81 键）。
- **留出曲库评测**：LCR 相对 `.pair`（前方双音箱）的留出曲库收益数字待后台曲库评测完成后补入，本节不预估收益；LCR 机制本身由 `--lcr` 门禁验证折叠闭合、反相抑制、回退与流式 LCR 连续性。

曲库实证评测（协方差 v1 `spatial-stack-v1` + 四向扩散底座，房间/峰值保护/限幅/头追全关，HRTF HQ；3 个环境发送底座 `def`（Mid 0.12 / Side 0.30）、`low`（0.20 / 0.45）、`high`（0.40 / 0.95）× 4 档（pair / 0.35 / 0.50 / 0.75）= 12 候选；Δ 均为 LCR − 同底座 pair，95% 配对 bootstrap CI）：

- **严格 smoke 生效验证**：8 首开发池曲目 × 16 场景（种子 880000）共 192 条记录，所有 LCR 候选 `CAND_CFG lcr=true` 且比例精确匹配 `lcrAmount`（JSON 解码键为 `next.lcrEnabled` / `next.lcrAmount`），与同底座 pair 逐场景指标差 16/16 非零（非空壳）。
- **留出场景集（72 首留出池，种子 880101，64 场景/底座，跨底座 n=192 对，冻结参数未按留出调参）**：
  - ΔIACC（去相关降低）随比例单调增大且显著：**0.35 → −0.0334 [−0.0361, −0.0309]**，**0.50 → −0.0491 [−0.0529, −0.0454]**，**0.75 → −0.0781 [−0.0838, −0.0726]**。
  - 曲风一致性：**7/7 个曲风层组均 ΔIACC 全为负**（20/20 带具体曲风标签场景跨底座均值 ΔIACC < 0；63/64 场景跨底座均值 < 0，192 对中 189 对为负）。
  - 代价同步单调上升（跨底座汇总）：双耳 SI-SDR 分别 −0.33 / −0.53 / −0.97 dB，侧声保真 SNR 分别 −0.31 / −0.50 / −0.88 dB（CI 均不含 0），Side/Mid 偏移分别 +0.84 / +1.22 / +1.89 dB。中置 SNR 变化 CI 均跨 0（不能宣称中置保真无损，只能说未见统计显著下降）。合成场景里耳谱/梳状均值有 −0.08~−0.13 dB 的表观改善。
- **真实歌曲整曲复核（6 首跨曲风留出 × 3 个 24 s 窗，每候选 n=18，跨底座 n=54 对，峰值保护/限幅关）**：IACC 同样下降（0.35 / 0.50 / 0.75 跨底座平均 ΔIACC 分别 −0.0435 / −0.0667 / −0.1124），**但合成场景的耳谱与梳状改善在真实整曲上没有复现，反而全部变差**：跨底座平均 Δ耳谱误差 **+0.264 / +0.436 / +0.774 dB**、Δ梳状 **+0.258 / +0.382 / +0.583 dB**、ΔSide/Mid **+1.14 / +1.67 / +2.62 dB**（随比例单调恶化）。关闭保护/限幅下平均真峰值（只记录、不作安全门）从 pair 的约 +3.8 dBTP 降至 +2.7 / +2.3 / +1.7 dBTP（衰减侧通道叠加峰的附带现象，按用户链路后续 Core Audio 数字衰减承担）。
- **结论与落点**：纯相干 LCR **保留为进阶/专家选项且默认关闭**（`lcrEnabled = false`，维持 pair 更忠实原曲中侧平衡），它是「正前中置更集中 + 更宽」的成像取舍而非保真升级。用户手动开启时的**初始比例定为 `0.35`**：它拿到 0.75 档约 43% 的 IACC 降幅，却只有约 35% 的 SI-SDR 与侧声 SNR 损失、约 44% 的 Side/Mid 偏移和约 34% 的整曲耳谱误差增幅；追求原曲音色还原请保持双音箱 pair。

## 四、房间评估与淘汰（4 引擎对比 → 保留 2 引擎）

### 实验方法与边界

- 因评测当时机器 load average 高达 **60–110** 产生严重争用，留出候选收敛为 **8 个**（2 个干房 + 6 个房间组，覆盖全部 4 个引擎）。每个候选跑满 **64 个随机场景纯净配对**（同基线 `B1` / `B2` 内配对，95% bootstrap CI）；另有整曲 **7 首跨曲风留出 × 3 窗 = 21 对**，以及开发集分层场景。
- `现场/Live` 层样本不足：dev 仅 2 首、hold 0 首，**无法对该曲风下强结论**。
- 指标均为数字域代理：IACC 去相关、耳谱误差染色、梳状残余、Side/Mid 能量、准备与渲染 CPU 时间，**不是真人盲听**。`B1` / `B2` 为两个分解/扩散底座（B2 为扩散底座），下文 Δ 均为「候选房间 − 同底座干房/参照」的配对差，负 ΔIACC 表示更去相关（更宽）。

### 淘汰 `Jacket` 内嵌房间（`jacket`）

- B1 留出 ΔIACC 仅 **−0.0029**，加宽幅度只有 Apple Reverb 的约 **1/9～1/7**（Apple B1 hold 为 **−0.0263**）。
- RT60、delay、damping 三个旋钮做单因子扫描时，对 IACC 的变化全部在 **±0.0017** 内且 95% CI 跨 0——旋钮在该路径上基本失灵。
- 听感与结构定位又和保留的分频镜像房间重叠。唯一优点是便宜（烘入预处理缓冲），不足以占一个引擎位。

### 淘汰 `rays`（镜像反射 + Apple Reverb）

- 与纯 Apple 共用 Apple 晚场，整曲耳谱染色基本相同：B1 整曲 Δ耳谱 **+0.1626 dB**（`rays`）vs **+0.1620 dB**（纯 Apple）。
- 宽度持续略窄于纯 Apple：`rays − apple` ΔIACC 留出 **+0.0034 [+0.0011, +0.0058]**、整曲 **+0.0042 [+0.0022, +0.0061]**，95% CI 均显著为正（更窄）。
- 渲染 CPU 比纯 Apple 贵约 **50%**（**0.31 s/窗** vs **0.19–0.21 s/窗**）；仅整曲梳状略低一点（**−0.0065 dB**）。
- 早反射镜像需求由保留的「分频镜像 + Jacket 晚混响」更强地覆盖，故独立 `rays` 引擎删除。

### 保留 `Apple Reverb`（默认引擎）

- **轻量高性价比加宽**：B1 dev ΔIACC **−0.0295**、hold **−0.0263**、整曲 **−0.0388**。准备开销几乎不增，图渲染 CPU 在有效房间里最低。
- **代价**：整曲耳谱染色（B1 整曲 **+0.162 dB**）与少量梳状上升（hold Δ梳状 **+0.0175**，95% CI 显著）。
- 在 B2 扩散底座上加宽减半（hold ΔIACC **−0.0128**）。

### 保留 `分频镜像 + Jacket 晚混响`（含重点推荐的八向 FDN 子档）

- **八向 FDN 晚场子档（`fdnEnabled = true`）表现最均衡、重点推荐**：
  - B2 hold：ΔIACC **−0.0156 [−0.0191, −0.0122]**（优于 Apple 在 B2 的 −0.0128）、Δ耳谱 **−0.0308 [−0.0447, −0.0169]**（显著更透明）、Δ梳状 **+0.0025 [−0.0141, +0.0191]**（95% CI 跨 0）、Δ Side/Mid **+0.339 dB**；跨曲风 ΔIACC 方向最一致（B1/B2 dev 各层均为负）。
  - 头对头 `calFDN − apple`：整曲 ΔIACC **−0.0045 [−0.0084, −0.0006]**（更宽）、整曲 Δ耳谱 **−0.0270 [−0.0406, −0.0133]**（耳谱更好）、hold Δ梳状 **−0.0147 [−0.0281, −0.0013]**（梳状更轻）。
  - **代价**：准备 CPU/墙钟最高——整曲每首准备多花约 **1.87 s**（**5.08 s** vs **3.21 s**）。适合离线整曲渲染，或不在意准备时间的聆听场景。
- **干净无 FDN 子档**：宽度只有 ΔIACC **−0.004～−0.005**，CPU 比 Jacket 内嵌旧房间贵约 **4 倍**，不作主推默认，只作轻微润色备选。

### Apple Reverb 旋钮消融（12 场景配对）

- **精确无效的旋钮**：纯 Apple 下改动 `lateRt60Seconds`、`earlyLevelDb`、`earlyDelayMs`（当时受测，现已随旧房间字段删除）、`lateDampingHz`，对 ΔIACC、耳谱、梳状、IR DRR 的影响**精确为 `0.00000`（95% CI `[0, 0]`）**。原因是 Apple Reverb 走工厂预设，不读取这些 Jacket 自管晚场/早场参数——这也是 EXT 文案不写 RT60 的原因。
- **真正强效的旋钮**：
  - `sideReverbBlend`：`0.25 → 0.45` 时 ΔIACC **−0.0220 [−0.0279, −0.0161]**，去相关显著增强。
  - `next.lateEnabled` 开关：关掉后去相关效果消失（ΔIACC **+0.0236**）。这也印证了 Apple 下该开关标签改为「启用 Apple Reverb」的必要性。
- **弱影响旋钮**：`erPreset`（工厂预设切换）与 `lateLevelDb` 虽被源码读取，但单因子影响很弱（ΔIACC 分别 **+0.0013** / **+0.0009**）。

## 五、布局评估与精简依据

- **保留 M/S 三路（`msThree`），定位「强宽度」选项**：
  - 宽度收益大：dev `sg=1, az=30` ΔIACC vs P/A A 为 **−0.1543 [−0.1754, −0.1332]**，hold 为 **−0.1517**（vs FID 为 **−0.1938**）；7/7 曲风 95% CI 全 `< 0`；整曲 IACC **0.556**（对照虚拟双音箱 `direct30` 为 **0.8065**）。
  - 代价是侧向能量增强换宽度：Side/Mid **+4.0～+7.2 dB**、耳谱 **+0.46 / +0.96 dB**、梳状 **+0.11～0.15 dB**、单声道折叠损失 **−1.28 / −2.90 dB**、响度低 **1～2.7 dB**。UI `SpatialLayout.msThree.detail` 已直接写明这些代价。
- **保留独立 Crossfeed（`crossfeed`），定位串音柔化而非外化**：
  - `outputDomain = speakerFeed`：电信号域串音混合，不经 HRTF，**不能和双耳域耳谱指标混比**。
  - CPU 约 **0.008 s/场景** vs P/A **0.65 s**（约 **80 倍**快），纯线性低算力，与 P/A 正交。
  - `−12 dB` 档留出同域相对原始立体声：ΔIACC **+0.0589 [+0.0373, +0.0804]**——物理含义是 crossfeed 把对侧信号混入本侧后，**左右相关性升高、左右声道向中间靠拢（串音柔化、柔化硬偏声像）**，不是声场变宽；耳谱指标 **0.80**、梳状 **0.30**。
  - `−3 dB` 强串音档梳状升至 **0.95**，且中心补偿使响度低 **1.36 / 2.18 dB**，因此日常推荐较轻档位（界面提示 `−12 dB` 左右较自然）。
- **删除独立「立体声环境床」布局**：
  - 干房 `yaw = 0` 时与虚拟双音箱 `direct30` 逐场景差全为 **0.00000**（含音乐双耳 SI-SDR 差也为 0）；相对 P/A 环境床路由反而更窄（hold ΔIACC **+0.0514 [0.0437, 0.0591]**）。
  - 唯一理论卖点是转头时声场世界固定，离线 `yaw = 0` 测不到，且可由现有环境路由与头动追踪覆盖。没有 P/A 替代不了的实测优势，故删除该布局，仅保留渲染器内部的测量用 `stereoBed` 连接。
- **删除五方向布局**：与独立中置职责重叠且实测耳谱/中央保真不优，删除前端五总线、`FrontPanner.swift` 与布局 case，校准 `three3` 归并到 LCR 3 总线。

## 六、PHASE 渲染后端（Build 93 曾删除；Build 94 起以修正版实时实验后端做回）

### Build 94 现状摘要（当前生效）

Build 94 重新加回 `SpatialBackend.phase`（`"PHASE"`）、`PhaseTransport.swift`（完全重写的 `@MainActor final class PhaseTransport`）、`usesPhase` 与 `canUsePhase`，以及 `next.backend` 目录键。`canUsePhase = (layout == .directStereo || layout == .adaptive)`，`effectiveBackend` 在不支持的布局下回退 `.hrtfHQ`；`trackerSource == .system` 且 `nativeTracking` 且有权限时由 `listener.automaticHeadTrackingFlags = [.orientation]` 原生接管。PHASE 输出到**系统默认输出设备**（旧版 `usePhaseOutput` / `usesSystemPhaseOutput` 劫持逻辑没有恢复），`engine.outputSpatializationMode = .alwaysUseBinaural`。离线导出、离线探针、离线评测与寻优（`SpatialBinauralLab`、`SpatialOptimizer`、`SpatialLabCenterView` 等）全部固定用 `HRTF HQ` 并明确标注代理关系。完整接线清单、坐标/四元数符号与 API 细节见 [Report-kimi.md](Report-kimi.md) 的 Build 94 增补报告。

### Build 93 当时的删除依据（历史证据保留）

> **口径说明**：以下为 **Build 93 当时**的删除依据，其中第 2 点「离线假分数无 `notes`」与第 4 点「`sendLevel` 双重衰减」已在 Build 94 分别通过**强制 `HRTF HQ` 代理并在结果 `notes` 追加明确标注**与**直接使用线性 `sendLevel = sideReverbBlend`**修正；第 3 点中的「锁系统默认输出设备与采样率」「`systemUptime` 估算进度」「强制 v1 与 `.points`」在 Build 94 也已消除（改为系统默认输出、引擎 `lastRenderTime` 扣减暂停样本、沿用 Jacket 现有 P/A 与布局总线）。

Build 93 当时将 PHASE 连 `SpatialBackend.phase`、`PhaseTransport.swift`、`usesPhase` / `canUsePhase` / `phaseSourceTranslation` 以及 Analyzer 的 PHASE 管线探测一并删除。当时的依据如下：

1. **公开 SDK 无离线 PCM 拉取接口**：`.manual` 调度模式只更新场景图；`renderingMode` 初始化仅在 visionOS 提供；push/pull 面向输入流，tap/external 拉取是私有 API。Jacket 的离线评测无法真正驱动 PHASE 输出。（此条在 Build 94 依然是公开 API 的硬约束，因此 Build 94 明确定位 PHASE 为实时实验后端并公开标注离线代理。）
2. **旧离线 PHASE 分数全是 HRTF HQ 假分数**（Build 93 时状态）：Jacket 所有离线评测（`SpatialBinauralLab`、`SpatialCorpusBenchmark`、`SpatialFullTrackAudit`）都强制把 PHASE 改回 `.hrtfHQ`。实测同设置只把 `next.backend` 在 `"PHASE"` 与 `"HRTF HQ"` 间切换跑 `corpus-bench`，产出 IACC、耳谱、梳状、SI-SDR、真峰值的 **max abs diff 全为 `0.0`**，且输出 JSON 没有回退 `notes` 标记——表面在测 PHASE，实际全是 HRTF HQ。**Build 94 修正**：保留离线固定 `HRTF HQ`，但在 `SpatialBinauralLab` 结果 `notes` 明确追加代理说明，UI 显示橙色「离线导出用 HRTF HQ」徽章与 L8 warnings，寻优候选也强制 `HRTF HQ` 排名。
3. **旧实时路径限制多**（Build 93 时状态）：锁系统默认输出设备与采样率、用 `systemUptime` 估算独立时钟进度；强制 v1 分解与 `.points` 环境；禁用 LCR、流式起播、WAV 导出、自定义 HRIR、标定、后级限幅与实时输入。**Build 94 修正**：不再劫持系统输出/时钟/音量，不强制 v1 或 `.points`，用引擎时钟计算真实进度；WAV 导出/离线评测仍离线走 HRTF HQ（已在 UI 与 notes 明示），不支持 Jacket 后级限幅（已写明原因与 `inspect` 状态），LCR 与暂停/继续/seek 在本地实时播放中支持并经真机验证。
4. **旧房间发送实现有双重衰减缺陷**（Build 93 时状态）：旧 `PhaseTransport.swift` 中房间 `sendLevel = sideReverbBlend * pow(10, levelDb/20)` 重复乘发送比例，EXT 参数下早场约 **−38.4 dB**、晚场约 **−42.4 dB**（`sideReverbBlend = 0` 时直接为 0）；只给前两路加 ER/LR flag，`apply` 不同步房间参数。**Build 94 修正**：`sendLevel` 直接用 0–1 线性 `sideReverbBlend`（早/晚场 entry 共用），只把房间挂到前方点声源，其余房间参数在 `inspect` 明确标不生效。

### Build 94 实测收益与边界总结

- **优势（本机实测）**：对互相独立的 L/R 去相关源，PHASE 的残余 IACC 更低——±30° 低频 0.638 vs HRTF HQ 0.704、中频 −0.068 vs +0.024；±45° 低频 0.373 vs 0.458、中频 −0.192 vs −0.099；±90° 低频 −0.073 vs +0.011。远侧向 ILD 大 4–5 dB（±90° PHASE +20.67/−21.28 dB vs HRTF HQ +15.69/−16.00 dB；±60° +16.40/−15.77 vs +14.19/−13.53），ITD 误差在 20 µs 量化内。`start(at:)` 精确定时实测误差 <0.15 ms。
- **边界（不强的地方）**：商业立体声母带 L/R 相关性高（抽测 4 首 0.97–0.99），P/A 环境残差比前方低 −26~−40 dB；把同一组 Jacket P/A 总线分别喂给两后端时，干声耳谱形状差只有 **0.48–0.50 dB**、梳状差 ≤0.016 dB、IACC 差 **0.0004–0.0058**，pair 干房 IACC `0.957 vs 0.959`——**PHASE 不会自动把窄声场变宽**，分离与宽度仍主要取决于上游 P/A 与环境路由。房间整曲对比与 Apple 互有胜负（多数梳状/耳谱差在 0.05 dB 内），仰角耳廓谱变化幅度略小于 HRTF HQ。因此 Build 94 把 PHASE 定位为**用户可手动切换的实时低串音取向实验后端**，所有内置预设默认 `HRTF HQ`（Build 95 起共 6 个，仍全部为 `HRTF HQ`）。

## 七、预设与电平策略说明

内置精选预设保持 4 个（`Resources/Presets/`，DMG 内附相同 JSON），全部为自适应布局 `adaptive`、后端 `HRTF HQ`、纯线性输出（`peakProtection = false`、`normalization = false`、`outputLimiter = false`）：

| 预设 | 分解内核 / 模型 | 环境路由与有效发送 | 前方 | 房间配置 | 升频 |
| --- | --- | --- | --- | --- | --- |
| `EXT-1` | 稳健 Wiener（`enhanced`） | `.quad` 四声道环境床；`midSend = 0.40`、`sideSend = 1.00` | 前角 ±32° | 轻 Apple Reverb（参数见下） | Jacket 2× Halfband 线性相位 FIR |
| `EXT-2` | Wiener P2（`pa-param-wiener-v1`） | `.quad` 四声道环境床；`midSend = 0.35`、`sideSend = 0.95` | 前角 ±30° | 轻 Apple Reverb（同 EXT-1） | Jacket 2× Halfband 线性相位 FIR |
| `FID-1` | 经典 PCA（`classic`） | `.diffuse` 四向扩散 + 参数映射（`parametricScene = true`）；`midSend = 0.12`、`sideSend = 0.30` | 前角 ±30° | 关房间：`erEnabled = false`、`next.adaptiveRoom = false` | 原生采样率（`upsampling = false`） |
| `FID-2` | 协方差 v1（`spatial-stack-v1`）+ 主声置信保护（`protectConfidence = true`） | `.diffuse` 四向扩散 + 参数映射；`midSend = 0.12`、`sideSend = 0.30` | 前角 ±30° | 关房间：`erEnabled = false`、`next.adaptiveRoom = false` | 原生采样率 |

EXT 轻量 Apple Reverb 实际写入参数：`next.room = "Apple Reverb"`、`erPreset = smallRoom`、`sideReverbBlend = 0.12`、`lateLevelDb = -24 dB`、`next.lateEnabled = true`（同时 `erEnabled = true`、`adaptiveRoom = true`；JSON 中 `earlyLevelDb = -20`、`centerReverbBlend = 0.12`）。**不写 RT60**：Apple Reverb 不读取 `lateRt60Seconds` 等 Jacket 晚场旋钮（消融中 ΔIACC 精确为 `0.00000`）。这套轻 Apple 房间在 72 首留出 × 64 场景（种子 `650101`）上梳状增量 95% CI 跨 0（与干房统计持平）且 IACC 显著更低（EXT-1 ΔIACC −0.00977、EXT-2 ΔIACC −0.00943，梳状增量 95% CI 分别为 [−0.0018, +0.0041] 与 [−0.0015, +0.0058]）。FID 两款保持干房直通，以避免人工早晚反射破坏原录音相干性。

- **真峰值与后级数字衰减**：预设假定 Jacket 输出之后用户的 Core Audio 后级有充足数字衰减。真峰值读数在电平界面仅作展示参考，不作为安全门；预设刻意不启用整曲峰值余量与后级限幅，换取纯线性 DSP。换到没有后级衰减的播放环境时，可在「输出与电平」手动开启「整曲峰值余量」或「双耳后级限幅」。
- 预设 JSON 为便携 canonical 形式，不包含个人本机偏航校准；导入/应用时保留本机头向校准。预设说明中不写个人曲名或本机用户目录路径。

## 八、验证门禁清单

验证口径：**实测通过：`package.sh --dmg` 内部 24 项门禁全部通过（两次完整打包均 `PACKAGE_EXIT=0`），独立单跑 24 项打包门禁 + 5 项 CI 套件共 29 项全部通过，`Scripts/check-portable-development.sh` 全部通过（exit 0）**。本节只列门禁与检查项名称；具体通过率与实测结果以 `Docs/Report-kimi.md` 的最终记录为准，本文不预先给出通过率结论。

- `Scripts/package.sh` 本地打包离线门禁（24 个 `JacketChecks` 套件）：
  - `--dsp-only`、`--apple-src`、`--release-101`、`--library-clock`、`--lrcself`、`--webdsp`、`--live-input`、`--yaw-calibration`、`--spatial-14`、`--spatial-dsp`、`--pa-ablation`、`--sample-rate-matrix`、`--integration-15`、`--spatial-wav-export`、`--pipeline-trace`、`--review-153`、`--review-154`、`--combination-gate`（断言预设候选 `>= 20`，当前 22 个候选 JSON）、`--spatial-basis`、`--nextgen-models`、`--pa-metric-selftest`、`--spatial-lab-core`（含活跃寻优基因在 `inspect` 中无 `inactiveReason` 的一致性断言）、`--spatial-lab-binaural`、`--spatial-corpus-core`。
- LCR 专项门禁：`JacketChecks --lcr`（折叠闭合、反相抑制、回退条件、流式 LCR 连续性）。
- 打包与链接静态检查：`otool -L` 断言 `JacketAnalyzer` 不链接 `MusicUnderstanding.framework`；内置 4 预设 JSON 不含已删除乐器引导/精修键；`--canonicalize-presets` 规范化预设检查。
- 房间与设置一致性检查：`SpatialPresetLinter` 的 `room-engine-fallback` 条件与 `phase-overrides` 强制改参规则的清理（Build 94 改为 `.info` 级 `phase-realtime-output` 提示）、`inactiveReasons` 与 `SpatialOptimizer` 基因 `isActive` 一致性、参数目录与 `parameterControl` case 覆盖核对（Build 93 为 80 键 / 80 case；Build 94 起为 **81 键 / 81 case**，含 `--spatial-lab-core` 内的 `PhaseBackendChecks.swift` 契约测试）。
- 已删除的旧门禁不再运行：`DiffusionChecks`、`SeparationChecks`、`RefinementChecks`、`LateSendBudgetChecks`（`Tests/Portable`）及 `Tests/RefinementLab`。
