# Jacket 0.18.0 验证与选型报告

本报告是 Jacket **0.18.0 (100)** 正式版（`main` 分支，tag `v0.18.0`）的统一技术与验证记录，替代此前各构建节点逐次叠加的历史增补记录。所有参数、测试指标与源码行号均对应当前正式版代码。

---

## 1. 版本边界与仓库收敛

- **正式版本**：`CFBundleShortVersionString = 0.18.0`，`CFBundleVersion = 100`，发布于 `main` 分支与 `v0.18.0` tag。
- **不兼容声明**：本版不考虑与旧版本配置、旧版偏好缓存或旧版自建预设 JSON 的向后兼容。官方发布说明、中英文 README 顶部均给出彻底卸载旧版（删除 `/Applications/Jacket.app`、清理 `app.jacket.audio` 偏好与缓存、`Application Support/Jacket` 与 Saved State）再全新安装的步骤；清理范围精确限定在 Jacket 自身数据，不触碰用户磁盘上的音频文件。
- **GitHub 仓库清理**：正式版发布时 `main` 指向该正式提交，其余远端分支全部移除；历史旧 GitHub Releases 与旧 tags 清除，只保留正式版 `v0.18.0` Release。仓库内已删除 0.15.x–0.17.1 及 0.18.1 的旧 `Docs/Release-*.md`、0.15 旧复审记录 `Review-0.15.*.md`、残留 L10/NMF/0.17 界面的 `Jacket-Settings-Mindmap.html` 及指向旧 tag 的失效链接。`Experiments/` 保留（`--combination-gate` 等测试依赖其中的候选预设集合）。
- **CI 工作流**：`.github/workflows/publish.yml` 改为仅 `workflow_dispatch` 手动触发（要求在 `main` 运行），移除了原先监听 `Docs/Release-0.18.1.md` 推送并硬编码校验 `0.18.1` 的自动发版逻辑，保留拒绝覆盖同名 tag Release 的保护。`macos-checks.yml` 的 `push` 分支收敛为 `[main]`。

---

## 2. 架构精简与参数目录契约

- **参数目录**：`SpatialStageCatalog` 共 **81 键**，与 `SpatialSettingsView.swift` 的 `parameterControl(for:...)` 的 **81 个 case** 一一对应（脚本核对双向差集为空、无重复）。所有 `desc("...")` 与原因映射键均落在目录内。
- **分解模型（5 个可选入口）**：经典 PCA（`classic`）、稳健 Wiener（`enhanced`）、协方差模型 `covarianceModel` 下的协方差 v1（`spatial-stack-v1`）、Wiener P2（`pa-param-wiener-v1`）与 APES（`priorAPES`）。删除 Music Understanding 相关模型与 NMF/WPE 精修链路。
- **环境路由（3 个）**：四声道环境床（`.quad`）、四向扩散（`.diffuse`，可选 E6 参数场景映射 `parametricScene`）、独立侧后方点源（`.points`）。
- **前方布局与 L/C/R**：自适应双音箱、虚拟双音箱等精简布局；L/C/R 为纯 DSP 相干中置（`ResidualRouting.allocate`），用 40 ms 包络与相干残差分配，不依赖外部 AI 分离。
- **房间引擎（2 个）**：`Apple Reverb`（`AVAudioUnitReverb` 工厂预设）与「分频镜像 + Jacket 晚混响」（`RoomEngine.calibrated`，几何早期反射 + 8 线 `DiffuseFDN` 晚场）。
- **设置界面信息架构**：
  - 空间调校侧栏只含 4 个菜单项：`分解与保护`、`环境发送`、`前方布局`、`房间声学`，**不显示任何 L0–L10 / L3–L7 字样**（内部诊断 `inspect` 仍按 11 级建模供探针与测试调用）。
  - 「双耳与头动」独立侧栏，分 `双耳渲染` 与 `头动追踪` 两个菜单项；头动灵敏度 `sensitivity` 位于「双耳与头动 → 头动追踪」（菜单索引 1，`SpatialSettingsView.swift:236` 与 `:975`），范围 `0.2...3.0`、步进 `0.05`（`:2235`）。
  - 窗口可自由缩放（最小尺寸与内容自适应约束允许放大与缩小），设置一次无需受固定小窗口限制；主界面滑动保持原生懒加载/平滑滚动路径。
- **规则检查（linter）**：无 `lcr-needs-nmf` 规则，无 `phase-overrides` 强制改参规则；PHASE 实时后端只给 `.info` 级 `phase-realtime-output` 提示与 `sideReverbBlend <= 0` 干声提示，不产生 `.error`。

---

## 3. 精度与总线格式

**结论：Jacket 自写的核心 DSP 数学内核大多用 Swift `Double`（Float64）计算，但跨模块总线与 `AVAudioEngine` 节点连接几乎全部是 `Float32`（`.pcmFormatFloat32`），部分中间环节（离线 P/A 的 OLA 累加、残差路由、扩散器递推）也在 Float32 中计算和累加。** 不能笼统宣称「空间链路全在 Float64」。

| 阶段 | 内部计算与状态精度 | 输出 / 总线精度 | 源码证据（`文件:行号`） |
| --- | --- | --- | --- |
| 解码 `ChunkDecoder` | 24-bit 整数经 Core Audio / `AVAudioConverter` 转 Float32，进入 `renderPass` 前逐样本 `Double(...)` 转 Double 数组 | 解码缓冲 Float32，SRC 输入 `[[Double]]` | `AudioPipeline.swift:637-667,703-739` |
| Jacket 多相 FIR SRC | `coefficients: [Double]`、`vDSP_dotprD` Double 点积、`pending: [[Double]]` 历史 | 在 `emit` 一次性 `vDSP_vdpsp` 落到 Float32 `AVAudioPCMBuffer` | `UpsamplingFilter.swift:141-157,363-498`；`AudioPipeline.swift:102-108,519-567` |
| Apple SRC（`AVAudioConverter`） | Apple 闭源内部不可见，输出 Float32 buffer 后转 Double 进 `emit` | Float32 总线 | `AppleMastering.swift:45-93`；`AudioPipeline.swift:570-572` |
| 模块总线 `SpatialChannels` / `PCMWindow` | `buffers`、`stereoBuffer`、`routed`、`lateBed` 显式 `.pcmFormatFloat32` | **Float32** | `SpatialPreprocessor.swift:24-61`；`SpatialScene.swift:18-21`；`PCMWindow.swift:25-38` |
| 复数与矩阵结构 | `Cplx`、`ComplexMatrix2`、`StereoCovariance` 元素全 `Double` | Double | `SpatialSTFTCore.swift:4-21,57-71`；`PrimaryAmbientCovarianceModel.swift:6-13` |
| 离线 P/A（v1、稳健 Wiener、经典 PCA、Wiener P2、APES） | 时域窗、`FFTSetupD`/`vDSP_fft_zipD`、协方差、特征值、求逆、掩膜、IFFT 全 Double；**OLA 每帧 `Float(...)` 后 `+=` 到 Float32 数组**（hop = n/4，稳态每样本 4 次 Float32 加法），环境残差为 Float32 减法 | **Float32** | `SpatialSTFTCore.swift:425-444`；`ModelPrimaryAmbientProcessor.swift:361-373`；`EnhancedPrimaryAmbientProcessor.swift:241-252`；`PrimaryAmbientProcessor.swift:116-124` |
| 实时外部输入 `OnlinePrimaryAmbient` | FFT、协方差、投影 Double，OLA `overlapL/overlapR: [Double]` **Double 累加**，最后转 `Float` 输出 | **Float32** | `OnlinePrimaryAmbient.swift:16-19,95,167-175` |
| M/S 零相位低通 | RBJ 系数与 `z1/z2` Double，但每遍末尾 `Float(y)` 写回 | **Float32** 原地写回（`:291`、`:300` 实测吻合） | `SpatialPreprocessor.swift:186-225,276-302` |
| `ResidualRouting.route` / `allocate` | `route` 增益与加减全 Float32；`allocate`（相干 LCR）包络用 Double 算，`center` 先落 Float32 后以其 Double 值反推残差保证 L+R 重建一致 | **Float32** | `ResidualRouting.swift:20-69`（`:45` 实测吻合） |
| 晚场 `LateField` / Comb / Allpass / `DiffuseFDN` | 延迟线 `[[Double]]`、反馈/阻尼/`SIMD8<Double>` 全 Double | 写 `lateBed` 时 `Float(y)` 落 **Float32** | `SpatialRoomProcessor.swift:7-99`；`SpatialAcoustics.swift:53-152` |
| Crossfeed | 延迟线与状态 `Double`（`:6-8` 实测吻合） | `Float(result.left)` 落 **Float32** | `CrossfeedProcessor.swift:5-43` |
| `SpatialRenderer` 与输出 | 节点连接格式 `.pcmFormatFloat32`；Hog 下物理流格式也设 Float32 | **Float32** | `SpatialRenderer.swift:86-215`；`OutputDeviceManager.swift:236-242` |
| 实时输入 `LiveInput` ASRC | C++ `jacketLiveRingRead` 中核与累加器 `double` 卷积后转 `float` | **Float32** | `LiveInputDSP.swift:50-53,108-131`；`LiveRing.cpp:77` |

**舍入量级与工程结论**：Float32 单次舍入噪声 RMS 约 −149 ~ −155 dBFS；对典型音乐（−20 ~ −14 dBFS），多次非相关舍入叠加后 SNR 仍在 120 dB 以上，远低于可闻门限和耳机底噪。Double→Float32 的主要落点在 ① SRC 后 `emit`、② 离线 P/A 的 OLA 累加、③ `route`/`allocate`、④ 晚场写出。`Double 内核 + Float32 总线` 在听感与指标上是透明的，无需为音质强行改全 Double AVAudio 图。

---

## 4. 升频位置、分家族滤波与设备策略

### 4.1 升频位置：保持「先升频后空间」（方案 A）

- 本地整曲播放（`AudioPipeline.prepare` 中 `renderPass` → `SpatialPreprocessor.process`）与离线 WAV 导出（`SpatialWAVExport`）都是**先 SRC 到目标率 `targetRate` → 写 Float32 缓冲 → 跑 P/A 与空间预处理 → 目标率下跑 HRTF HQ**（`AudioPipeline.swift:290-301` 附近）。
- 对照方案 C（源率先做双耳 HRTF 渲染再升频到目标率）在真实曲库配对样本与扫频/脉冲/相关脉冲串共 62 组案例上：高频段出现 HRTF HQ 本身镜像/暗化特性被一并放大的问题，且时变头动下差距进一步扩大；工程上还面临分总线合并重采样、lookahead 对齐与流式冲刷复杂度。故 **0.18.0 保持方案 A 不变**。完整数据见 [SRC.md](SRC.md)。

### 4.2 分源家族 2× 滤波（44.1k 与 48k 各自最优）

- **44.1 kHz 族 2×（→88.2 kHz）**：Halfband 19 kHz / **120 dB**（65 taps / 0.726 ms，纹波 0.01 dB，线性相位）。避免 140 dB 在 44.1 kHz 下核膨胀到 91 taps（1.02 ms）；20 kHz 实测仅 −0.024 dB。
- **48 kHz 族 2×（→96 kHz）**：Halfband 19 kHz / **140 dB**（65 taps / 0.667 ms，纹波 0.01 dB）。18–21 kHz 平坦，主瓣 ±0.5 ms 外振铃能量比 −84.4 dB。
- **为什么不追求无限深的阻带衰减**：DAC 芯片内部本身有数字插值滤波，HRTF HQ 也会限制有效超声带宽；过深阻带（如 150–160 dB）会拉长抽头与主瓣宽度、加重时域振铃能量和群延迟，而带外收益在实际链路中冗余。放宽到 19 kHz / 120–140 dB 在保留 18 kHz 内完美通带的同时换取更紧凑的时域表现。
- **配套 2× 对 HRTF HQ 的实测收益**：干净 Apple HRTF HQ 在 2×（96k）渲染比原生 48k 在 16 / 18 / 19 / 20 kHz 分别多保留 **+0.64 / +1.60 / +2.29 / +3.06~3.65 dB**（8 kHz 及以下 ≤0.02 dB）。6 个非极端预设（EXT/FID/CTR）48k → 96k 总分全部上升（EXT-1 64.62→65.41、EXT-2 69.84→71.50、FID-1 64.94→68.23、FID-2 68.20→68.90、CTR-1 76.03→77.00、CTR-2 78.74→79.55），Si-SDR 均提高；仅 FID-1 经典 PCA 因固定 `fftSize = 1024` 在 96k 窗长减半（21.33→10.67 ms），`timbre` 微降 0.49 分（84.66→84.17），已在文档如实标注。
- **非 2× 回退核（Kaiser 18 kHz / 120 dB）**：由纯函数 `UpsamplingDevicePolicy.jacketKernelSpec` 统一供给播放、导出和设置页预览。当基础滤波是 Halfband 而目标非精确 2× 时自动回退（用户自填非半带规格不覆盖）。实测 0–18 kHz 最大偏差 0.0000 dB；主瓣 ±0.5 ms 外前/后振铃能量比 −48.9 / −48.8 dB（44.1k 源）与 −70.9 dB（48k 源），优于 Halfband 19k 规格和 Apple Mastering（−28.1 dB），同时抽头更少、群延迟更低。

### 4.3 设备感知采样率策略（`UpsamplingDevicePolicy`）

- **内置端点（耳机等）**：默认 `.familyFactor`（源家族倍率/预设 2× 目标）。
- **外置设备（如 USB DAC）仅开升频、不开空间**：默认 `.deviceMaxRate`（升到设备报告的最高支持输入采样率），默认开启 192 kHz 整曲内存护栏（5 分钟 Float32 立体声在 192 kHz 约 439.5 MiB，384 kHz 约 879 MiB），可关闭护栏解锁到 384 kHz 硬上限，或手动改同族最高倍率 `.deviceFamilyMaxRate` / `.familyFactor`。
- **外置设备开空间音频**：目标率一律限制为**最高 2× 家族目标**（44.1k→88.2k、48k→96k；源本身高于 2× 目标时按原生率直通；目标不受支持时回落同族 ≤2× 已支持率），关空间后恢复原偏好。

---

## 5. 8 个内置精选预设与验证数据

预设选型与验证遵循以下纪律：调参搜索只在开发集上进行，定稿后用**从未参与调参的独立留出曲**（随机曲目抽样、随机头位 yaw）与独立人声刺激检验；评价不依赖单一总分，而同时看外部化子分、`wrapAroundFraction`、耳谱误差、梳状、C50、静音间隙回声峰值、低频量感与相关性、人声偏角和转头漂移，避免特定角度或特定曲风下的「纸面优胜」。指标解释注意：强去相关扩散场会使左右耳总能量趋于相等（ILD→0），单点源 HRTF ILD 查表法此时会读出虚假偏角，因此扩散型预设（CIN/OUT）以音乐 IR 方向分布、对白频谱/C50 与纯人声刺激偏角为主。

### 5.1 实测基线（留出集）

下表为真实曲留出集均值口径（与 4.2 节的合成夹具总分口径分开，不混算）：

| 预设 | 耳谱误差 dB ↓ | 梳状 dB ↓ | IACC | Side/Mid Δ dB ↑ | 留出安全率 |
| --- | --- | --- | --- | --- | --- |
| EXT-1（轻 Apple 房间） | 0.5633 | 0.5231 | 0.7221 | 1.783 | 100% |
| EXT-2（轻 Apple 房间） | 0.4732 | 0.2780 | 0.7430 | 1.361 | 100% |
| FID-1（干房） | 0.1088 | 0.0939 | 0.7971 | 0.228 | 100% |
| FID-2（干房） | 0.0755 | 0.0869 | 0.8037 | 0.053 | 100% |

轻 Apple 房间相对同预设干房的对照（同口径留出集）：EXT-1 开启后 ΔIACC = −0.00977（95% CI [−0.01131, −0.00823]），EXT-2 ΔIACC = −0.00943（[−0.01090, −0.00797]），两者 Side/Mid 均约 +0.20 dB，耳谱误差与梳状变化区间跨 0，说明「轻房间增强空间感但几乎不增加染色」在统计上成立；FID 保持干房以追求最低绝对染色。

### 5.2 中心结像稳定（CTR-1 / CTR-2）与窄化补偿

- **CTR-1** 用 L/C/R 0.22 + 保守环境发送（Mid 0.08 / Side 0.35）+ 干房，把中置能量最大程度留在相干中置声道；**CTR-2** 用 L/C/R 0.26 的同时，把 Side 发送拉高到 1.00（Mid 0.15）并叠加轻 Apple `smallRoom`（−26 dB），用高去相关侧向环境弥补 L/C/R 带来的宽度收窄。实测 L/C/R 开启后未出现单声道抵消塌陷（低频与中频重建稳定）。
- `CenterLockProbe.measure`（60 Hz 模拟追踪链，中心静态偏移 / 动态转头漂移 RMS）：

| 预设 | 44.1k | 88.2k（2×） | 48k | 96k（2×） |
| --- | --- | --- | --- | --- |
| CTR-1 | 0.04° / 3.62° | **0.22° / 3.30°** | 0.19° / 4.70° | **0.37° / 3.67°** |
| CTR-2 | 0.11° / 3.88° | **0.18° / 3.25°** | 0.13° / 4.59° | **0.31° / 3.40°** |
| FID-1（关追踪参照） | 0.20° / 21.83° | 0.35° / 22.06° | 0.32° / 21.80° | 0.48° / 22.02° |

2× 下 CTR 静态中心偏移 ≤0.37°，动态转头漂移（约 3.3–3.7° RMS）显著优于关追踪参照（约 22° RMS）。评测目标中专门设有 `centerLock`（UI「中心结像稳定」），权重为 `imaging 0.34 / stability 0.34 / timbre 0.14 / separation 0.12 / externalization 0.06`（`SpatialLabContract.swift:53-54`），强制约束 L/C/R 窄化与音色染色。

### 5.3 CIN-1（极端沉浸影院）实测摘要

- **对白与环绕兼顾**：留出中置对白刺激静态偏角仅 **+0.25°（96k）/ +0.30°（48k）**；音乐 IR 中频侧后（|az|≥60°）能量占比 **0.60 / 0.55**，后方（|az|≥100°）占比 **0.30 / 0.24**。
- **8 线 FDN 厅堂标定**：纯晚场 125 Hz T20 实测 **1.26 s**、宽带 T20 **0.81 s**（`lateDampingHz = 3400` 让高频尾音快收，避免糊对白）；耳谱误差 **1.38–1.39 dB**。在新音节间隙探针下 `sylPeak` 为 −12.50 / −12.05 dB、C50 +1.83 / +1.86 dB，属于平滑厅堂尾音而非逐音节重说的离散回声。
- **长片流式路径**：60 秒真实曲库片段、96 kHz 下走 `AudioPipeline.prepare`，`streaming = true`、`canAppend = true`，分块首块 **0.53 s** 就绪（整曲 2.54 s），共 6 次渐进前缀，流式完成与整曲最终双耳渲染 SNR = **42.32 dB**、0 非有限样本、帧数完全一致。代价是分块总计算墙钟约为整曲 2.5 倍（6.27 s vs 2.54 s），换取即时起播和长片内存/磁盘缓冲能力；分块窗口导出帧数上限提升到 5.2 亿帧（96 kHz 约 90 分钟）。

---

## 6. `OUT-1` 极限外化的回声定位与去回声重构

### 6.1 问题与探针

初版 `OUT-1` 使用稀疏 8 线 FDN 晚场、`lateLevelDb = -9` dB 高湿声、`distanceRolloffFactor = 1.7` 距离滚降。实听反馈「出现回声一样的东西」。

探针设计：6 个 35 ms（250–3500 Hz）音节噪声爆发、间隔 400 ms（每个音节后约 365 ms 纯静音间隙），经产品 `SpatialPreprocessor` + HRTF HQ 离线渲染，在 3 个头位 yaw（−15°/0°/+15°）下取均值，测量音节爆发后 **60–380 ms 静音间隙**内最大 10 ms 功率相对原音节功率之比 `sylPeak`、间隙平均功率比，以及全链双耳 IR 的语音 C50 与 Schroeder 衰减。

### 6.2 单因子消融（48 kHz）

| 方案 / 单因子改动（其余参数同初版 `OUT-1`） | `sylPeak` dB（越接近 0 越像重说） | 间隙平均功率比 dB | C50 dB ↑ | Lab 外部化子分 | 耳谱误差 dB |
| --- | --- | --- | --- | --- | --- |
| 初版 `OUT-1`（问题版） | **−1.37** | −9.96 | +0.85 | 97.5 | 2.44 |
| 干净参照 `EXT-1` | −34.79 | −46.54 | +2.24 | 70.6 | 1.16 |
| 仅关闭房间引擎 | **−57.36** | −68.52 | +2.31 | 67.0 | 2.22 |
| 仅 FDN 晚场电平 −9 → −18 dB | −9.90 | −18.48 | +2.06 | 99.7 | 2.17 |
| 仅 FDN 晚场电平 −9 → −22 dB | −13.86 | −22.44 | +2.21 | 98.3 | 2.16 |
| 仅距离滚降 1.7 → 0 | −10.55 | −19.13 | +2.10 | 100.0 | 2.17 |
| 仅阻尼 1.5 kHz → 5.5 kHz | −1.65 | −9.50 | +0.65 | 97.6 | 2.44 |
| 仅 `midSend` 0.45 → 0.20 | −1.37 | −9.96 | +0.38 | 97.2 | 2.27 |
| 仅路由 `.points` → `.quad` | −1.37 | −9.96 | +1.93 | 94.3 | 2.73 |
| 仅路由 `.points` → `.diffuse` E6 | −1.37 | −9.96 | +0.75 | 97.2 | 2.14 |
| 仅早期镜面改弱 | −1.38 | −9.96 | +0.85 | 97.5 | 2.44 |

**根因判定**：关闭房间后回声消失 56 dB，证明回声来自房间晚场而非 P/A 分解或路由本身；FDN 只有 8 条基础延迟 30–74 ms 的延迟线，在短 RT60 下 60–200 ms 区间回声未密化成平滑混响，形成可辨的离散拍击；`lateLevelDb = -9` 的高湿声与距离滚降压低干声约 10 dB 共同把拍击推到与原句几乎等响（−1.37 dB）。调阻尼、改路由、改早反射均不能解决；单纯压湿声到 −22 dB 也仍有 −13.86 dB 间隙峰值。因此弃用 FDN，改 `Apple Reverb` `mediumHall`（工厂平滑混响）+ `sideReverbBlend = 0.25` 发送、`lateLevelDb = -23` 电平、`distanceRolloffFactor = 0`、`midSend = 0.32 / sideSend = 1`、`ambientAngle = 118°`、前角 `55°`、`primaryStatisticalShrinkage = 0.20`、头追开灵敏度 1.0。

### 6.3 全新独立留出集验收

留出纪律：另抽 **18 首从未使用过的留出曲**（与上一轮 19 首验证曲交集 0、与全部开发调参曲交集 0），每首随机头位 yaw，另用全新留出人声刺激；48 kHz 原生与真实多相 Halfband 2× 96 kHz 下并列测试。

| 预设 | 采样率 | `sylPeak` dB ↓ | 间隙平均功率比 dB ↓ | C50 dB ↑ | Lab 外部化子分 ↑ | `wrapAround` ↑ | 耳谱误差 dB ↓ | 梳状 dB ↓ | 160–300 Hz `rho0` ↓ | LF 量感均值/最差 dB |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **OUT-1（本版）** | 48 kHz | **−30.40** | −33.53 | +2.30 | 98.2 | 0.859 | 2.03 | 1.48 | 0.849 | +0.66 / +0.08 |
| **OUT-1（本版）** | 96 kHz (2×) | **−30.21** | −33.27 | +2.29 | 98.7 | 0.872 | 2.07 | 1.47 | 0.849 | +0.65 / +0.07 |
| 初版 OUT-1（淘汰） | 48 / 96k | −1.37 / −1.02 | −9.96 / −9.59 | +0.85 / +0.70 | 97.5 / 98.1 | 0.926 / 0.925 | 2.44 / 2.46 | — | 0.745 / 0.743 | +0.25 / −0.40 |
| EXT-1 | 48 / 96k | −34.79 / −35.60 | −46.54 / −46.78 | +2.24 / +2.13 | 70.6 / 71.1 | 0.304 / 0.319 | 1.16 / 1.17 | — | 0.877 / 0.877 | +0.33 / −0.17 |
| CIN-1 | 48 / 96k | −12.50 / −12.05 | −18.59 / −18.27 | +1.83 / +1.86 | 92.4 / 92.8 | 0.705 / 0.710 | 1.38 / 1.39 | 1.57 / 1.60 | 0.886 / 0.886 | +0.64 / +0.28 |

- 8 个内置预设在 48/96 kHz 的官方 Lab 安全门全部 `gate = 1`，静态 lint 零 `.error` / 零 `.warning`。
- **物理取舍如实说明**：去掉离散拍击后，单声道 30–250 Hz 晚场 IACC 回升到约 0.998（初版 0.867 部分来自离散回声打散尾部）；80 Hz 以下零滞后相关 `rho80` 为 0.975，纯 35–60 Hz 单声道次低频受 `bassProtection` 与 STFT 物理分辨率限制仍主要留在前方主声总线。改善最明显的是 **80–300 Hz 低频与厅堂包围感**，而非让 30 Hz 纯次低频变成完全不相关的立体声。当前版本因去掉距离滚降，`OUT-1` 原始响度只比 `EXT-1` 低 **0.95–1.00 dB**，无需专门调大音量。

---

## 7. Hog 独占、非独占采样率与 PHASE 实测

本机为 Apple Silicon（M4 Pro），使用 BlackHole 虚拟回环设备（可控采样率与无扬声器外放干扰）和耳机端点做 Core Audio 层实测，以下实验均不修改系统永久配置（测试后 Hog owner 释放为 −1、标称率恢复）。

### 7.1 为什么 PHASE 下必须旁路 Hog

- PHASE 的 `PHASEEngine` 公开接口**没有指定输出 AudioDeviceID 的能力**，其内部音频会话输出跟随 macOS 当前系统默认输出设备；而 Jacket 给设备加 Hog 独占后，macOS 会在约 150 ms 后把系统默认输出切到其它非独占设备。此前未旁路时实测 PHASE 串到内置扬声器（`MacBook Pro Speakers`）且回环端 `self = 1`（无信号）。
- **0.18.0 实现**：当 `currentSettings.usesPhase` 为真时，`effectiveHog = false` 并释放本进程持有的 Hog（`hogModeEnabled` 用户偏好保留，切回 HRTF HQ 自动恢复独占）。进入 PHASE 的条件排程用令牌 `phaseBackendTransitionToken` 防重入，等待「系统默认输出 == 所选设备 且 设备标称采样率 == 目标率」连续两轮轮询稳定后才真正排程；离开 PHASE 时恢复 Hog。
- **BlackHole 实测结果**：初始为 PHASE 与运行中热切换 `HRTF HQ → PHASE → HRTF HQ` 两种场景下，PHASE 播放 1000 Hz 测试音时，BlackHole 捕获信号 `self = 0`（不串内置扬声器）且回环输出频率精确为 **1000.00 Hz**（无变调、无倍速）。因此结论是：**PHASE 本身不能配合 Hog 独占使用，Jacket 已在软件层自动处理这个矛盾。**

### 7.2 非 Hog 自动同步设备标称采样率

- `OutputDeviceManager.configure` 新增参数 `syncNominalRateWithoutHog`（默认 `false`，不影响 `WebAudioBridge`；Jacket 主播放链路传入开启），在设备支持且允许切钟时写 `kAudioDevicePropertyNominalSampleRate`。
- **BlackHole 实测**：目标率依次改为 `48k → 88.2k → 96k → 44.1k`，设备标称采样率全部自动跟随切换，`kAudioDevicePropertyHogMode` owner 始终保持 **−1**（未开独占），同时 1000 Hz 测试音输出频率始终为 **1000.00 Hz**（不变调）。

### 7.3 Hog 暂停 1.5 秒自动释放与恢复重独占

- 新增 `hogPauseAutoReleaseEnabled`（默认 `true`，设置页「输出与电平 → 输出设备与独占」有独立开关，状态文案 `hogStatusSummary` 实时显示）。0.1 s 周期 `tick()` 驱动状态机：暂停持续 ≥1.5 s 且本进程持有 Hog 时释放 Hog；恢复播放时重新独占并写回目标采样率。
- **实测断言（Python 驱动 20+ 断言全部通过）**：
  1. 播放中开启 Hog（owner 为本进程 PID）且目标率锁在 88.2 kHz；
  2. 暂停仅 0.4 s（<1.5 s）→ **不释放**；
  3. 关闭开关后长暂停 → **不释放**；
  4. 默认开关下暂停超 1.5 s → Hog owner 变为 **−1**（第三方可正常占用）；
  5. 释放期间模拟第三方把标称率改到 48 kHz → 恢复播放后自动重独占并**回锁 88.2 kHz**，1000 Hz 测试音频率保持 **1000.00 Hz**（不变调）；
  6. `stop()` 正确释放 Hog，系统默认输出设备不受影响。

---

## 8. 验证方法局限与主观听感的关系

- 像「侧后方独立点源（`.points`）」这类配置，在单点源 IACC/ITD 或静态总分表上未必总是第一，但声场包围感与特定空间方位感可能更讨喜；反之，某些总分极高的强混响配置如果产生离散拍击（如初版 `OUT-1` 的 `sylPeak = −1.37 dB`），就是致命的信号级缺陷，不能用「主观喜好差异」解释或掩盖。
- 本报告对所有淘汰/保留决策都区分两类证据：**致命信号缺陷门**（离散重说回声、削波、非有限样本、不可接受的单声道低频反相抵消、声道串线/变调）与**连续听感折中维度**（染色 vs 包围、宽窄 vs 中置稳定）。淘汰主要落在致命缺陷、冗余无效分支与重复引擎上，保留的 8 个预设在各自方向留有不同听感取向。
- 数字评测不含个人 HRTF 差异、耳机频响/佩戴泄漏与听音偏好；PHASE 因无 macOS 公开离线 PCM 拉流接口，离线探针对 PHASE 使用明确标注的固定代理而非静默伪造分数。最终请以耳机实听（或导出 WAV 对比）为准。

---

## 9. 正式版打包、门禁与产物验收结果（本机实测）

以下检查全部在本机对最终 `0.18.0 (100)` 代码与产物真实运行并通过：

1. **打包与 24 项内建门禁**：`zsh Scripts/package.sh --dmg` 返回 `PACKAGE_EXIT=0`（耗时约 1 分 31 秒），日志无 `FAIL`；`--spatial-lab-core` 输出 `PASS Bundled preset JSON gate — 8 presets (EXT 2, FID 2, CTR 2, CIN 1, OUT 1) import/export round-trip, canonical keys and safety invariants OK` 与 `INFO phase contract offline checks passed (81 catalog keys)`；`--combination-gate` 等组合门禁同步通过。ad-hoc 签名、DMG 制作、`Jacket-0.18.0-Presets.zip` 校验（`unzip -t` 全 OK）全部完成。
2. **额外 CI 与后端回归**（在打包产物的同一 Release 二进制上单独运行）：
   - `--render-14`、`--directional-room`、`--lcr`、`--adaptive-dsp`、`--stream-tests` **5/5 全部 PASS**；
   - `--phase-e2e` **PASS**（播放/暂停/seek/单次自然完成回调与前后系统默认输出、Tap 数量不变）；
   - `bash Scripts/check-portable-development.sh` **PASS**（仓库代码与脚本无本机绝对路径硬编码）。
3. **独立只读挂载核验**：
   - `CFBundleShortVersionString = 0.18.0`、`CFBundleVersion = 100`；`codesign --verify --deep --strict` 通过；
   - `otool -L` 确认 `Jacket` 与 `JacketAnalyzer` 均链接 `PHASE.framework`，均**不**链接 `MusicUnderstanding.framework`；
   - App 内 `Contents/Resources/Presets/` 与 DMG 根目录 `精选预设/` 共 **16 份 JSON** 全部为 `HRTF HQ`、`upsampling = true`、`factor = 2`、`converter = jacket`、`filter44k`（Halfband 19k/120dB）、`filter48k`（Halfband 19k/140dB）且三项电平保护全关；其中 `OUT-1` 满足 `next.room = Apple Reverb`、`erPreset = mediumHall`、`directionalTail = false`、晚场开启、`ambient = 独立侧后方声源` / `ambientAngle = 118`、`distanceRolloffFactor = 0`、`trackingEnabled = true` 且 `sensitivity = 1`；
   - 两份随包预设说明 `README.md` 均含 `0.18.0 (100)`；DMG 内 `shasum` 校验一致。
4. **隔离 GUI 验收**（复制 DMG 内 App 到临时目录，Bundle ID 改为 `app.jacket.audio.verify180` 并重签，绝不触碰真实偏好与进程）：
   - **窗口缩放自检**（`JACKET_SETTINGS_RESIZE_SELFTEST`，exit 0，`pass = true`）：`windowResizableStyleMask = true`，`minContentSize = [880, 540]`，`setContentSize` 到 `[1360, 900]` 与 `[940, 620]` 均精确生效；模拟 25 Hz 播放/电平通知风暴 1.6 秒（40 ticks）期间 `SpatialStudioView` body 重算次数为 **0**（`studioBodyEvalsDuringStorm = 0`），CPU 用时约 459 ms —— 窗口可自由放大缩小，主界面无播放通知驱动的无效全页重绘。
   - **页面快照目视验收**：`参数预设` 页完整渲染 8 张内置卡片（含 `OUT-1` 去回声说明文字与正确配置摘要）；`空间调校` 顶部菜单为 `分解与保护 | 环境发送 | 前方布局 | 房间声学` 四项，全页无 L 编号；`双耳与头动` 顶部菜单为 `双耳渲染 | 头动追踪`，`头动追踪` 菜单内完整显示「头动追踪灵敏度（偏航增益）」滑块与数值输入框（单位 `×`）。另注：离屏无边框快照下 SwiftUI 桥接的 `NSSwitch` 初始外观不重绘，但同图内 `中厅`（默认中房）、`0.25`（默认 0.30）、Wiener P2 与独立侧后路由均精确等于 `OUT-1.json` 值，且源码核实 `imported`/`normalize`/`preservingYawCalibration` 均不修改 `enabled`/`adaptiveRoom`，真实「应用…」写入 `player.spatialSettings` 后空间、房间与头追均为开启。
   - **6 秒正常启动冒烟**：无环境变量正常启动隔离副本，6 秒后进程保持健康存活，随后 SIGTERM 正常退出；测试后已执行 `defaults delete app.jacket.audio.verify180` 并删除临时 App 副本，确认无残留测试进程，系统原有 `/Volumes/Jacket` 旧挂载也已卸载清理。
5. **正式版产物指纹**：
   - `Jacket-0.18.0.dmg`：`10,456,030` 字节，SHA-256 `cf024cc0ce64c6c5e38c40cc9e712bfca0ed72a18843dc9fbc2706e10accd7e4`（随附 `Jacket-0.18.0.dmg.sha256` 校验一致）。
