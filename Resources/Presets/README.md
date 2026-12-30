# Jacket 0.18.1 内置精选预设（8 个）

本目录包含 8 个精选 `.json` 预设（2 外部化 `EXT` + 2 保真 `FID` + 2 中心结像稳定 `CTR` + 1 极端沉浸影院 `CIN` + 1 低频极限外化 `OUT`）。App 内「参数预设」页可一键应用、载入空间草稿或导出，DMG 根目录 `精选预设/` 内附相同文件。源码目录只放预设 JSON 与本说明。

适用版本：`0.18.1 (97)`。八个预设均为便携 canonical JSON，采用 `adaptive`（自适应空间增强 / P/A）布局、`HRTF HQ` 双耳后端与纯线性电平输出，不含已删除的 Music Understanding 乐器引导、NMF/WPE 精修或旧多分辨率/E7/E4 键。应用预设时保留你的本机头动偏航校准；本机偏航方向校准字段（`yawOverride(for:)` 对应项）属于活着的校准功能，预设本身不带个人校准值。

## 8 个预设最新配置总表

| 预设文件 | 方向 | 分解算法模型 | 环境路由与有效发送 | 前方配置 | 房间真实参数 | 升频与峰值/限幅策略 |
| --- | --- | --- | --- | --- | --- | --- |
| `EXT-1.json`（EXT-1 · 稳健环绕外部化） | 外部化 | 稳健 Wiener（`primaryAmbientAlgorithm = enhanced`） | 四声道环境床 `.quad`（`next.ambient = 四声道环境床`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.4`、`next.sideSend = 1`（有效 Mid 0.40 / Side 1.00）；`ambientAngle = 115°` | 自适应前角 `sideAzimuthDeg = 32°`（±32°）；未开相干中置 | **轻 Apple Reverb**：`next.room = "Apple Reverb"`、`erPreset = smallRoom`、`sideReverbBlend = 0.12`、`lateLevelDb = -24`、`next.lateEnabled = true`；`erEnabled = true`、`adaptiveRoom = true`（JSON 另有 `earlyLevelDb = -20`、`centerReverbBlend = 0.12`） | 配套 Jacket 2× 升频（`upsampling = true`、`converter = jacket`、`factor = 2`），分源家族滤波：44.1k 族 Halfband 19 kHz / **120 dB**、48k 族 Halfband 19 kHz / **140 dB**（纹波均 0.01 dB、线性相位，`filter44k`/`filter48k` 字段写入 JSON，应用预设时自动开启分家族开关）；`peakProtection = false`、`normalization = false`、`outputLimiter = false` 纯线性 |
| `EXT-2.json`（EXT-2 · P2 清透宽场） | 外部化 | Wiener P2（`primaryAmbientAlgorithm = covarianceModel`、`modelVersion = pa-param-wiener-v1`） | 四声道环境床 `.quad`；`adaptiveAmbientBlend = 1`；`next.midSend = 0.35`、`next.sideSend = 0.95`（有效 Mid 0.35 / Side 0.95）；`ambientAngle = 115°` | 自适应前角 `sideAzimuthDeg = 30°`（±30°）；未开相干中置 | **同 EXT-1 的轻 Apple Reverb**：`Apple Reverb` / `smallRoom` / `sideReverbBlend = 0.12` / `lateLevelDb = -24` / `next.lateEnabled = true`，`erEnabled = true`、`adaptiveRoom = true` | 同 EXT-1（Jacket 2× FIR + `filter44k` 19k/120dB、`filter48k` 19k/140dB；关闭整曲峰值余量、响度归一与后级限幅） |
| `FID-1.json`（FID-1 · 经典 PCA 保真） | 保真 | 经典 PCA（`primaryAmbientAlgorithm = classic`） | 四向扩散 `.diffuse`（`next.ambient = 四向扩散`）+ 参数声源映射（`experiments.parametricScene = true`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.12`、`next.sideSend = 0.3`（极低发送） | 自适应前角 `sideAzimuthDeg = 30°`（±30°） | **干房关闭**：`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`、`centerReverbBlend = 0`（`next.room` 存储字段虽保留默认 `"Apple Reverb"`，但开关关闭不生效） | 配套 Jacket 2× 升频（`upsampling = true`、`factor = 2`、`converter = jacket`，分家族 `filter44k` 19k/120dB、`filter48k` 19k/140dB）；`peakProtection = false`、`normalization = false`、`outputLimiter = false` 纯线性 |
| `FID-2.json`（FID-2 · v1 置信保真） | 保真 | 协方差 v1（`primaryAmbientAlgorithm = covarianceModel`、`modelVersion = spatial-stack-v1`）+ 主声置信保护（`next.protectConfidence = true`） | 四向扩散 `.diffuse` + 参数声源映射（`experiments.parametricScene = true`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.12`、`next.sideSend = 0.3`（极低发送） | 自适应前角 `sideAzimuthDeg = 30°`（±30°） | **干房关闭**：`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`、`centerReverbBlend = 0` | 配套 Jacket 2× 升频（同 EXT 的分家族 Halfband 规格，`upsampling = true`、`factor = 2`）；关闭整曲峰值余量、响度归一与后级限幅 |
| `CTR-1.json`（CTR-1 · 人声钉心） | 中心结像稳定 | 协方差 v1（`modelVersion = spatial-stack-v1`）+ **纯 DSP 相干中置 L/C/R**（`next.lcrEnabled = true`、`lcrAmount = 0.22`） | 四声道环境床 `.quad`（`next.ambient = 四声道环境床`），保守环境发送 `midSend = 0.08`、`sideSend = 0.35`；`adaptiveAmbientBlend = 1` | 前方张角 `sideAzimuthDeg = 30°`、`speakerRadiusMeters = 1.8` | **干房关闭**（`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`） | 配套 Jacket 2× 升频（分家族 Halfband 规格，`upsampling = true`、`factor = 2`）；纯线性（`peakProtection/normalization/outputLimiter = false`） |
| `CTR-2.json`（CTR-2 · 稳心宽场） | 中心结像稳定（偏宽场） | 协方差 v1 + **纯 DSP 相干中置 L/C/R**（`lcrEnabled = true`、`lcrAmount = 0.26`） | 四声道环境床 `.quad` + **高侧向发送补偿宽度**（`sideSend = 1.0`、`midSend = 0.15`） | 前方张角 `sideAzimuthDeg = 28°`、`speakerRadiusMeters = 1.5` | **轻 Apple 房间开启**（`Apple Reverb`、`smallRoom`、`sideReverbBlend = 0.12`、`lateLevelDb = -26`、`noTail` 缺省即晚混响开启、`adaptiveRoom = true`） | 配套 Jacket 2× 升频（分家族 Halfband 规格，`upsampling = true`、`factor = 2`）；纯线性（`peakProtection/normalization/outputLimiter = false`） |
| `CIN-1.json`（CIN-1 · 极端沉浸影院） | 极端沉浸环绕（影音场景） | Wiener P2（`covarianceModel` + `pa-param-wiener-v1`，`primaryStatisticalShrinkage = 0.22`） | 四向扩散 `.diffuse`（`四向扩散`）+ E6 参数映射（`parametricScene = true`），E6 点位 ±65° 与 ±128°、扩散度 `spreadAmount = 0.95`；`midSend = 0.42`、`sideSend = 1`（有效 Mid 0.42 / Side 1.00） | `sideAzimuthDeg = 46°`（±46°）+ **L/C/R 相干中置开**（`lcrEnabled = true`、`lcrAmount = 0.26`）；`distanceRolloffFactor = 0.6`（参考半径 1.2 m） | **分频镜像 + Jacket 晚混响 8 向 FDN 开**：`next.room = "分频镜像 + Jacket 晚混响"`、`directionalTail = true`、`mediumHall`（比例 1.75）、`lateRt60Seconds = 0.72`（FDN 低频设计 RT60 1.26 s，实测 125 Hz 带 T20 1.26 s）、`lateDampingHz = 3400`、`lateLevelDb = -13`、`sideReverbBlend = 0.12`（弱早期镜面）、`earlyLevelDb = -20`；`adaptiveRoom/erEnabled = true` | 配套 Jacket 2× 升频与分家族 `filter44k`/`filter48k`（同 EXT）；纯线性；`streamingAnalysis = true`、`progressiveStart = true`（长片渐进起播） |
| `OUT-1.json`（OUT-1 · 低频极限外化） | 极限外部化（含低频外推） | Wiener P2（`covarianceModel` + `pa-param-wiener-v1`，`primaryStatisticalShrinkage = 0.22`） | 独立侧后声源 `.points`（`独立侧后方声源`），`ambientAngle = 115°`（±115° 两点）；`midSend = 0.45`、`sideSend = 1`（有效 Mid 0.45 / Side 1.00） | `sideAzimuthDeg = 58°`（±58° 宽前角）；**未开 L/C/R**（避免低频拉回正中）；距离滚降突出房间场：`speakerRadiusMeters = 2.2`、`distanceReferenceMeters = 1.0`、`distanceRolloffFactor = 1.7` | **分频镜像 + Jacket 晚混响 8 向 FDN 开**：`mediumRoom`（比例 1.0）、`lateRt60Seconds = 0.7`（FDN 低频设计 RT60 0.70 s，实测 125 Hz 带 T20 约 0.70 s）、`lateDampingHz = 1500`、`lateLevelDb = -9`、`sideReverbBlend = 0.12`、`earlyLevelDb = -20`；`adaptiveRoom/erEnabled = true` | 配套 Jacket 2× 升频与分家族 `filter44k`/`filter48k`；纯线性；`streamingAnalysis = false`（与 EXT 一致的整曲准备） |

头动与灵敏度默认策略：
- 两款外部化预设 `EXT-1` / `EXT-2` **默认开启头动追踪**（`trackingEnabled = true`、`manualYawEnabled = false`），来源 `visionCamera`（摄像头 Vision 人脸），**灵敏度 `sensitivity = 2.0`**（`smoothing = 0.2`）——强调大幅度转头的空间牵引感，相应代价是固定点世界锁定误差较大。
- 两款中心结像稳定预设 `CTR-1` / `CTR-2` **同样默认开启头动追踪**，但为「转头时声像钉在房间原位不漂」优化：**灵敏度接近 1 倍**（CTR-1 为 `0.99`、CTR-2 为 `0.98`，补偿预测轻微前冲），配快响应低延迟滤波链（`smoothing = 0.85`、`oneEuroMinCutoff = 7.0`、`oneEuroBeta` 0.10 / 0.12、`next.predictionMS` 35、`maxYawDeg = 60`）。实测纯追踪链角度误差在 60 Hz 仅 ~0.40° RMS（默认滤波为 4.19°，`sens=2` 即使调好滤波仍约 18°）。
- 两款保真预设 `FID-1` / `FID-2` 保持 `trackingEnabled = false`（固定正前保干声结像）。
- 首次开启摄像头追踪若系统请求权限请允许；也可在「双耳与头动 → 头动追踪」把来源切为耳机传感器或关闭追踪。

其它共同默认项：8 个预设 `spatial.enabled = true`、`layout = .adaptive`、`adaptiveAmbientBlend = 1`、后端 `HRTF HQ`、`upsampling = true`（Jacket `factor = 2`）与分家族 Halfband 滤波、`peakProtection/normalization/outputLimiter = false`。`primaryStatisticalShrinkage`、`maxYawDeg`、`smoothing` 按各预设方向设定（原 6 个多为 0.3 / 60° / 0.2，CIN-1 与 OUT-1 分别为 0.22 / 60° / 0.85 与 0.22 / 75° / 0.85）；环境路由使用当前保留的 `.quad`、`.diffuse` 与 `.points`；房间引擎为保留的 `Apple Reverb`（EXT 与 CTR-2 轻房间）与 `分频镜像 + Jacket 晚混响`（CIN-1 与 OUT-1 使用其 8 向 FDN 晚场，其余保持干房）。

## 房间策略：为什么 EXT 开轻 Apple 房间、FID 保持干房

### EXT 轻 Apple 房间的生效旋钮与“不写 RT60”的原因

EXT-1 / EXT-2 开启的是轻量 **Apple Reverb**（`AVAudioEnvironmentNode.reverbParameters` 共享工厂混响）。12 场景配对旋钮消融表明，Apple Reverb 下真正强效的调节量是：

- `sideReverbBlend`（侧混响发送比例）：0.25 → 0.45 时 ΔIACC **−0.0220 [−0.0279, −0.0161]**，去相关显著增强；预设取温和的 `0.12`。
- `next.lateEnabled`（界面标签「启用 Apple Reverb」）：它控制整个 Apple 湿声，关掉后去相关效果消失（ΔIACC **+0.0236**）。EXT 必须设为 `true` 并同时打开 `erEnabled` / `adaptiveRoom` 才能让湿声真正发出。
- `erPreset`（此处 `smallRoom`）与 `lateLevelDb`（此处 `-24 dB`）虽被源码读取，但单因子影响较弱（ΔIACC 分别 +0.0013 / +0.0009），轻档组合的作用主要是配合低侧发送提供轻度空间包裹。

**本说明与预设文案不写 RT60（不写具体 RT60 秒数）**：纯 Apple Reverb 下改动 `lateRt60Seconds` 对 ΔIACC、耳谱、梳状和 IR DRR 的影响**精确为 `0.00000`（95% CI `[0,0]`）**，`earlyLevelDb` 和 `lateDampingHz` 同样精确为 0（当时一并受测的 `earlyDelayMs` 也已随旧字段删除）。Apple 工厂预设根本不读取这些 Jacket 自管混响旋钮，写出 RT60 数值只会误导用户以为它在生效。真正被这些 RT60/阻尼参数驱动的是另一个引擎「分频镜像 + Jacket 晚混响」的独立晚场 `LateField`（含可选八向 FDN `next.fdnEnabled`，进阶层可调，实测透明度和梳状表现均衡，适合不介意准备时间的场景），不是 EXT 这里选用的 Apple 轻房间。

### 轻 Apple 房间实测依据（EXT 开房间的来源）

在 **72 首未参与选型的留出曲目 × 64 个随机场景**（种子 `650101`）上，逐场景配对「轻 Apple 房间 − 同预设干房」（95% 配对区间）：

| 预设（房间 − 同预设干房） | ΔIACC ↓ | ΔSide/Mid Δ dB | Δ耳谱误差 dB | Δ梳状纹波 dB |
| --- | ---: | ---: | ---: | ---: |
| EXT-1 + 轻 Apple Reverb（已写入预设） | −0.00977 [−0.01131, −0.00823] | +0.207 [+0.184, +0.230] | −0.0087 [−0.0175, +0.0001] | +0.0012 [−0.0018, +0.0041]（跨 0） |
| EXT-2 + 轻 Apple Reverb（已写入预设） | −0.00943 [−0.01090, −0.00797] | +0.203 [+0.181, +0.224] | −0.0075 [−0.0161, +0.0011] | +0.0022 [−0.0015, +0.0058]（跨 0） |

两款 EXT 都是 IACC 显著下降（更去相关、更宽）、Side/Mid 侧后分离提升，而**梳状纹波增量 95% CI 跨 0（与干房统计持平）**，耳谱误差变化也不显著。更早一轮更重的候选（侧发送 0.20、晚场 −18 dB）虽然 IACC 降得更多，但梳状上升统计显著，因此没有采用。另外，旧 Jacket 内嵌房间与 `rays`（镜像 + Apple）引擎已因实测加宽弱或不如纯 Apple 且 CPU 更贵而整库淘汰；房间引擎目前只剩 Apple Reverb 与分频镜像两款。

### FID 干房定位

保真方向的目标是低染色、低耳谱/梳状误差与原声相干性保留。人工早晚反射会给原录音直达声叠加额外能量，与保真目标直接冲突。实测两款 FID 干房在整曲对照中耳谱误差与梳状都很低（见下表），因此 `FID-1` / `FID-2` 保持 `erEnabled = false`、`next.adaptiveRoom = false` 的干房直通，并保留极低环境发送（0.12 / 0.30）与参数映射。若给 EXT 应用后不喜欢任何混响，在「空间调校 → 房间声学」关掉「启用 Apple Reverb」即可回到对应干房状态。

6 首跨曲风留出整曲（完整 `AudioPipeline.prepare` + HRTF HQ 离线渲染，每首 3 窗）参考记录：

| 候选 | 耳谱误差 dB ↓ | 梳状 dB ↓ | IACC | Side/Mid Δ dB | 安全率 |
| --- | ---: | ---: | ---: | ---: | ---: |
| **EXT-1（0.18.1 预设实际值，轻房间）** | 0.5633 | 0.5231 | 0.7221 | 1.783 | 100% |
| **EXT-2（0.18.1 预设实际值，轻房间）** | 0.4732 | 0.2780 | 0.7430 | 1.361 | 100% |
| FID-1 干房（0.18.1 保持关房间） | 0.1088 | 0.0939 | 0.7971 | 0.228 | 100% |
| FID-2 干房（0.18.1 保持关房间） | 0.0755 | 0.0869 | 0.8037 | 0.053 | 100% |

> 对照参考（0.18.0 干房状态）：EXT-1 干房整曲耳谱 0.5100 / 梳状 0.5132 / IACC 0.7381，EXT-2 干房耳谱 0.4202 / 梳状 0.2551 / IACC 0.7566。EXT 轻房间以极小的耳谱/梳状变化换取更低的 IACC 与更高的侧后分离。选型纪律上，候选筛选与冻结使用开发集曲目，上述留出曲目在选型前未参与调参。所有指标均为 HRTF HQ 数字域代理指标，不替代个人耳机盲听；现场/Live 曲风样本极少，不对该曲风单独下结论。

## 电平、真峰值与 Core Audio 后级数字衰减

八个预设统一采用**纯线性输出**（`peakProtection = false`、`normalization = false`、`spatial.outputLimiter = false`），原因和边界如下：

- **依赖 Jacket 之后充足的 Core Audio 数字衰减**：预设假定 Jacket 输出的信号进入你的 Core Audio 后级（系统音量、DAC 数字增益或外部衰减链）时已有充足数字衰减余量，因此不在 Jacket 内部做整曲峰值余量扫描或后级限幅，避免额外增益级或压缩改变瞬态与相干性。
- **真峰值仅作展示、不作安全门**：设置界面与诊断里显示的真峰值（dBTP）读数只是观测参考，本版本不把它当作触发自动保护或判定预设“安全”的门禁条件；预设表中的「安全率 100%」是历史评测中对应的样本阈值统计口径，不表示播放链路自动限幅保护开启。
- **何时手动打开保护**：如果你把 Jacket 直接推到没有后级数字衰减的全音量 DAC/功放，或听到削波风险，请到「设置 → 输出与电平」手动打开「整曲峰值余量」（会扫描整曲并可能静态整体衰减）或「双耳后级限幅」（`outputLimiter` 开关就在该页「数字电平与响度管理」卡内）。`ceilingDB` 存储值为 `-1` dB，但 `peakProtection = false` 时不生效。


## Build 96 原 6 预设统一配套 2× 升频与分家族 Halfband 实测依据（Build 97 新增两款亦沿用同一规格）

### 为什么 6 个预设（含 FID 与 CTR）现在都配套 2×

- 6 个预设的双耳后端全部是 `HRTF HQ`。干净 `AVAudioEnvironmentNode` HRTF HQ 点源实测（以 1 kHz 对齐）：2×（96k）渲染比原生 48k 在 **16 kHz 多保留 +0.64 dB、18 kHz +1.60 dB、19 kHz +2.29 dB、20 kHz +3.06~3.65 dB**（8 kHz 及以下差异 ≤0.02 dB）。因此涉及 HRTF HQ 的内置预设统一配套 Jacket 2× 升频（`upsampling = true`、`factor = 2`、`converter = "jacket"`），`applyListeningPreset` 同时会把本设备「优先固定 96 kHz」偏好暂时置为 `false`，避免固定 96k 劫持预设的 2× 家族目标率（关闭预设或手动改回偏好不受影响，偏好按设备记忆）。
- **为什么分家族滤波**：44.1 kHz 家族用 Halfband 19kHz/120dB（65 taps / 0.726 ms，避免 44.1k 下 140 dB 触发的 91 taps / 1.02 ms 核膨胀，20 kHz 实测仅 −0.024 dB）；48 kHz 家族用 Halfband 19kHz/140dB（65 taps / 0.667 ms，18–21 kHz 全平坦、±0.5ms 外振铃能量比 −84.4 dB）。两张规格分别存入 JSON 的可选字段 `filter44k` 与 `filter48k`（`ListeningPreset` 标准 Codable 支持，缺省为 `nil` 时沿用统一 `filter`）。预设目标率为 2×，直接运行 Halfband；若用户在外置非空间改选非 2× 目标率，Halfband 会按统一回退规则使用 Kaiser 18kHz/120dB 线性相位规格。

### 2× 对 6 个预设的实际影响（本机实测，非推测）

内置合成夹具 `SpatialBinauralLab.evaluate`（HRTF HQ、`useAppleBinaural = true`，各自对应 `.externalization` / `.fidelity` / `.centerLock` 目标；与下文 12 首留出真人曲均值表口径不同，单独列出）：

| 预设 | 48k 总分 → 96k(2×) 总分 | 频谱误差 dB（48k → 96k） | 梳状 dB（48k → 96k） | mean Si-SDR dB（48k → 96k） | 安全门 |
| --- | --- | --- | --- | --- | --- |
| EXT-1 | 64.62 → **65.41** | 1.164 → 1.170 | 0.943 → 0.940 | 10.21 → **10.52** | 全部通过 |
| EXT-2 | 69.84 → **71.50** | 1.240 → 1.251 | 0.883 → 0.860 | 12.01 → **12.48** | 全部通过 |
| FID-1（经典 PCA） | 64.94 → **68.23** | 0.976 → 1.054 | 1.576 → 1.512 | 9.26 → **10.61** | 全部通过 |
| FID-2（协方差 v1） | 68.20 → **68.90** | 0.954 → 1.011 | 1.594 → 1.561 | 9.88 → **10.19** | 全部通过 |
| CTR-1 | 76.03 → **77.00** | 0.775 → 0.813 | 1.253 → 1.213 | 10.71 → **11.01** | 全部通过 |
| CTR-2 | 78.74 → **79.55** | 1.206 → 1.216 | 0.892 → 0.849 | 10.71 → **11.01** | 全部通过 |

- **FID-1 固定窗影响如实说明**：经典 PCA（`PrimaryAmbientProcessor`）固定 `fftSize = 1024, hopSize = 256`，在 2×（96k）下物理窗长从 21.33 ms 缩到 **10.67 ms**、hop 从 5.33 ms 缩到 2.67 ms，窗函数频响与频率分辨率会改变。实测合成夹具下总分上升主要来自分离度/SI-SDR（mean Si-SDR 9.26 → 10.61 dB、梳状 1.576 → 1.512 dB），而纯音色分 `timbre` 从 **84.66 微降到 84.17**、频谱误差从 0.976 微升到 1.054 dB。其余 v1 / P2 / 稳健 Wiener 模型窗长按物理时长缩放，受采样率翻倍影响更小。
- **中心结像 1× / 2× 对照**（`CenterLockProbe.measure`，60 Hz 模拟追踪链，中心偏移 ° / 动态转头漂移 RMS °）：

| 预设 | 44.1k | 88.2k（2×） | 48k | 96k（2×） |
| --- | --- | --- | --- | --- |
| CTR-1 | 0.04° / 3.62° | **0.22° / 3.30°** | 0.19° / 4.70° | **0.37° / 3.67°** |
| CTR-2 | 0.11° / 3.88° | **0.18° / 3.25°** | 0.13° / 4.59° | **0.31° / 3.40°** |
| FID-1 | 0.20° / 21.83°（关追踪） | 0.35° / 22.06° | 0.32° / 21.80° | 0.48° / 22.02° |

在 2× 下 CTR 静态中心偏移仍 ≤0.37°、动态转头漂移反而略优于原生率，L/C/R 独立中置在 2× 链路下稳定有效。

### 外置设备升频策略与 Kaiser 非半带高频边界（Build 96 实测）

- **内置端点（如 External Headphones）**：默认 `.familyFactor`，保留原有「源家族 2×/4× 或固定 96k」行为；非空间也可手动下拉切换其它策略。
- **外置设备（如 USB DAC）非空间默认**：默认 `.deviceMaxRate`（升到设备报告的最高输入采样率，尊重非空间场景的用户自主性，模式按设备 UID 记忆）。默认开启 `deviceMaxRateMemoryGuardEnabled`（192 kHz 整曲内存保护上限），用户可在同页一键关闭以解锁到设备绝对最高（硬钳 384 kHz，对齐导出上限）；也可下拉自由改选 `deviceFamilyMaxRate`（同家族最高 4×/2×/1× 整数倍）或 `familyFactor`（2×/4× / 固定 96k）。内存参考：5 分钟整曲 Float32 立体声在 192 kHz 下约 **439.5 MiB**、384 kHz 下约 **879 MiB**（非空间纯立体声开升频走整曲预渲染内存分配）。
- **外置设备开空间音频**：无论 `RateMode` 选哪项（含 `fixed96Active` 或 4× 偏好），目标率一律限制为**最高 2× 家族目标**（44.1k → 88.2k、48k → 96k；源本身已高于 2× 目标时按原生率直通不升，目标不被 DAC 支持时回落同族 ≤2× 的已支持率）。固定 96k 与倍率控件此时禁用并显示橙色原因；关掉空间音频后自动恢复用户原偏好。
- **线性相位、低前振铃与 18 kHz 原则（Halfband 非 2× 回退）**：统一由纯函数 `UpsamplingDevicePolicy.jacketKernelSpec` 决定，播放（`AudioPlayer.loadCurrent`）、离线 WAV 导出（`spatialExportSettings`）与「升频与滤波」页频响/抽头预览三处共用同一份核规格：
  - 目标为精确 2× 时保持 Halfband（44.1k 族 19k/120dB、48k 族 19k/140dB）；
  - 当基础滤波是 Halfband 而目标非 2×（如外置升满 192k、fixed96 或 4×）时，Halfband 结构上不能直接用，自动回退到 **Kaiser 18 kHz / 120 dB / 0.01 dB 严格线性相位多相**；
  - **用户自己选的非半带规格（Kaiser 等）参数完全保留不改**（非 2× 下 `compatibleWithConversion` 确保线性相位），不强行覆盖用户自填参数。
- **为什么回退选 Kaiser 18k/120dB（本机真实重采样实测）**：严格线性相位；0–18 kHz 最大偏差实测 **0.0000 dB**（17.5k、18k 均 +0.000 dB，18 kHz 以内完美）；Jacket 原生口径（真实插值脉冲主瓣 ±0.5 ms 外等长窗）前/后振铃能量比为 **−48.9 / −48.8 dB**（44.1k 源，优于 19k/120 的 −41.6/−41.1 dB、19k/140 的 −40.1/−39.6 dB 与 18k/150 的 −45.4/−45.7 dB）和 **−70.9 dB**（48k 源，优于 19k/140 的 −54.4 dB），远好于 Apple Mastering 的 −28.1 dB；同时抽头更少、群延迟更低（44.1k→192k 为 93 taps / 1.04 ms vs 19k/120 的 123 taps / 1.38 ms；48k→192k 为 69 taps / 0.71 ms），阻带仍有约 126 dB 抑制。代价恰为允许的 18 kHz 以上边缘让位：44.1k 源 19k −0.25 dB、20k −5.7 dB；48k 源 19k 仅 −0.04 dB、20k −0.99 dB。
- **Hog 锁钟事实**：未开 Hog 独占时 DAC 物理时钟保持当前值（例如 External Headphones 实测为 44.1 kHz），Jacket 内部目标率即便升到 192 kHz，引擎输出端仍会经 Core Audio 转回 DAC 当前时钟；只有开 Hog 且允许切钟（播放中）时 DAC 才真正锁到目标采样率。


## Build 97 新增两款极端预设：`CIN-1`（极端沉浸影院）与 `OUT-1`（低频极限外化）

两款预设都在原有 6 个基础上新增，原 6 个 JSON 文件参数零改动。参数目录仍为 81 键（全部使用现有参数组合，无新增目录键），均为 canonical `exported()` JSON。

### 选参纪律与候选规模

- **开发集与留出集完全隔离**：候选筛选只从曲库 manifest 的 **Dev 集（108 首）** 抽样片段。低频外化累计评测 **122 组**去重空间配置（跨 4 轮，每轮在 10 个固定的「曲目片段 × 头位 yaw（−32°…+30°）」场景上配对比较）；影院方向累计评测 **100 组**去重空间配置（在 10 个 OST/Live/摇滚/人声/电子开发集片段上配对比较）。
- **留出集一次性验证**：参数写入文件并规范化后，才在**完全不重叠的 `heldoutIDs` 19 首留出曲目片段**（覆盖 6 个曲风层，各自配不同头位 yaw）与**留出集人声 `HOLD-062` 中置通道**上一次性测试，未按留出结果回头改参。脚本核验调参曲目与留出曲目 ID 交集为 **0**。8 个预设（新 2 + 原 6）在 **48 kHz 原生率**与 **96 kHz 2× 率**（先用 Halfband 把输入真实重采样到 96k 再跑 96k 全链 P/A 与房间渲染）下分别测量。
- **自建低频测量口径的原因**：产品 Lab 的 `spectrumErrorDb` 网格从 250 Hz 起、晚场 IACC 限 500 Hz–4 kHz；而普通音乐在 35–80 Hz 窄带的 `max|IACC|`（允许时差对齐后取峰）对所有预设几乎都等于 1——因为真实外部点源本身就是双耳相干的，高 IACC 不等于在脑内。因此本测试额外对候选输入 **30–250 Hz 带限纯单声道噪声（L=R）**，提取全链双耳脉冲响应（含 FDN `lateBed` 与房间镜面），测直达窗（0–6 ms）与晚场窗（60–300 ms）IACC、晚场/直达能量比及 15 个全周角 HRTF 基准的 NNLS 方向投影（±25° 头位平均）；音乐指标同时报告零滞后相关 `rho0`、低频增益平衡与单声道折叠保护。

### 留出集实测对照（各率为同一组 19 首留出场景均值；8 个预设在两种速率下 Lab `gate` 全部通过）

| 预设 | 采样率 | 外部化维度子分 | `wrapAroundFraction` | 耳谱误差 dB ↓ | 梳状 dB ↓ | mean Si-SDR dB | 单声道低频晚场 IACC ↓ | 单声道低频晚/直达 dB | 音乐 80–160 Hz `rho0` | 音乐 160–300 Hz `rho0` | LF 量感均值 / 最低 dB | LF 单声道折叠最低 dB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `OUT-1` | 48 kHz | **97.5** | 0.926 | 2.44 | 1.59 | 11.9 | 0.869 | +0.8 | 0.934 | 0.739 | -0.04 / -1.7 | -1.1 |
| `OUT-1` | 96 kHz | **98.1** | 0.925 | 2.46 | 1.65 | 12.3 | 0.867 | +2.0 | 0.934 | 0.739 | -0.05 / -1.8 | -1.1 |
| `EXT-1` | 48 kHz | **70.6** | 0.304 | 1.16 | 0.94 | 10.2 | 0.999 | -2.5 | 0.969 | 0.861 | +0.30 / -0.6 | -0.7 |
| `EXT-1` | 96 kHz | **71.1** | 0.319 | 1.17 | 0.94 | 10.5 | 0.998 | -2.7 | 0.969 | 0.861 | +0.30 / -0.6 | -0.7 |
| `EXT-2` | 48 kHz | **69.9** | 0.299 | 1.24 | 0.88 | 12.0 | 0.999 | -2.5 | 0.970 | 0.869 | +0.30 / -0.7 | -0.7 |
| `EXT-2` | 96 kHz | **70.6** | 0.319 | 1.25 | 0.86 | 12.5 | 0.998 | -2.7 | 0.970 | 0.869 | +0.30 / -0.7 | -0.7 |
| `CIN-1` | 48 kHz | **92.4** | 0.705 | 1.38 | 1.57 | 11.9 | 0.966 | -1.5 | 0.964 | 0.856 | +0.36 / -1.1 | -1.0 |
| `CIN-1` | 96 kHz | **92.8** | 0.710 | 1.39 | 1.60 | 12.3 | 0.947 | -1.3 | 0.964 | 0.856 | +0.36 / -1.1 | -1.0 |
| `CTR-2` | 48 kHz | **70.8** | 0.255 | 1.21 | 0.89 | 10.7 | 0.999 | -2.4 | 0.967 | 0.852 | +0.22 / -0.8 | -0.7 |
| `CTR-2` | 96 kHz | **71.2** | 0.270 | 1.22 | 0.85 | 11.0 | 0.998 | -2.6 | 0.967 | 0.852 | +0.22 / -0.8 | -0.7 |


### 影院与中心结像补充实测（留出集）

- **`CIN-1` 对白与环绕**：留出集人声（`HOLD-062` 中置对白刺激）静态偏角仅 **+0.25°（96k）/ +0.30°（48k）**（对比 EXT-1 +0.76°/+0.74°、CTR-2 +0.73°/+0.71°）；音乐相关 IR 的中频侧后（|az|≥60°）能量占比 **0.60（96k）/ 0.55（48k）**，后方（|az|≥100°）占比 **0.30（96k）/ 0.24（48k）**。纯 FDN 晚场实测 125 Hz 带 T20 RT60 **1.26 s**、宽带 T20 **0.81 s**（`lateDampingHz = 3400` 让 3.4 kHz 以上高段快衰减，低频房间铺开而高频人声尾音收得快）。耳谱误差 **1.38–1.39 dB**，明显低于强外化点源方案常见的 2 dB 左右。
- **为什么不用「总混音 ILD 漂移」给 CIN/OUT 的排名做单一裁决**：`CenterLockProbe` 的角度表由单一点源 HRTF ILD 标定，适用于追踪单一中置声源；当环境去相关场强提高后，左右耳总能量趋于相等（ILD→0），点源查表会把扩散场读出虚假的偏角/漂移。实测同一组追踪链参数下，纯人声刺激测得的动态漂移在各 CIN 候选间变化很小（约 11.8–12.6° RMS），而总混音读数随环绕扩散比例从 ~11° 变到 ~16°。因此 CIN 选型以「留出音乐 IR 方向分布 + 对白频谱/直混比 + 人声刺激偏角」为主，点源 ILD 口径如实并列为参考。
- **`OUT-1` 低频外推与物理边界（诚实说明）**：单声道 30–250 Hz 激励下晚场 IACC 从各对照预设的 **0.998–0.999 降到 0.867（2×）/ 0.869（48k）**，晚场/直达能量比从 −2.5~−2.7 dB 提升到 **+2.0 dB（96k）/ +0.8 dB（48k）**；19 首留出音乐上 80–160 Hz 零滞后相关从 0.967–0.973 降到 **0.934**、160–300 Hz 从 0.852–0.889 降到 **0.739**，同时低频量感均值只 **−0.05 dB**（19 个场景最差 −1.8 dB），LF 单声道折叠最低 **−1.1 dB**（比不相关立体声自然折叠 −3 dB 还高，无反相抵消）。官方 `externalization` 维度子分 **98.1（96k）/ 97.5（48k）**，`wrapAroundFraction` **0.925/0.926**（约 EXT-1 的 3 倍）。
  - **代价**：这是刻意「极端」预设——耳谱误差升至 **2.44–2.46 dB**（EXT-1 为 1.16 dB，低染色不如 EXT/FID），距离滚降压低干声直达使**原始输出电平比参考低约 5 dB**（等响需开大音量约 5 dB；同时数字余量更大，契合本预设假定后级 Core Audio 有充足衰减的前提）。注意 `externalization` 目标加权总分（0.51–0.54）因权重同时惩罚音色与静态锁定而低于其外部化子分，属预期定位差异。
  - **物理极限**：Jacket `adaptive` P/A 的 `bassProtection` 与 STFT 频率分辨率使**纯 35–60 Hz 单声道次低频**仍主要保留在前方主声总线；改善最显著的频段是 **80–300 Hz 低频段与 30–250 Hz 房间扩散尾场**。头戴耳机在 <60 Hz 本身缺乏生理 ITD/ILD 方向线索，个人 HRIR、耳机密封与世界锁定头追开关都会影响实际「头外感」。建议实听后微调：若觉得低频太散可略降 `lateLevelDb` 或距离滚降；若喜欢 EXT 的夸张转头牵引可把灵敏度从 1.0 改到 2.0。

### 长片流媒体路径实测（`CIN-1`）

在 60 秒真实曲库混合片段上、2× 目标 96 kHz 下走产品 `AudioPipeline.prepare`：

- `PlaybackPlan` 返回 `streaming = true`、`canAppend = true`（可分块渐进起播）。分块流式**首块前缀 0.53 s 就绪**（整曲准备完成需 **2.54 s**），共回调 6 次渐进前缀；流式完成与整曲准备的最终双耳图渲染对比 **SNR = 42.32 dB**、0 非有限样本、输出帧数完全一致（重叠块重算只带来窗口边界微差）。
- 代价是分块流式**整段总计算耗时更高**（本机该 60 秒片段总墙钟 6.27 s vs 整曲 2.54 s，约 2.5× 计算量换取 0.53 s 即时起播和长曲分块/磁盘缓冲能力），适合电影/剧集等长内容；分块窗口导出 WAV 时帧数上限从 6400 万帧提高到 5.2 亿帧（96 kHz 下约 90 分钟）。

## 使用提示

- 外部化两款默认用 `.quad` 四声道环境床：实测在宽环绕、梳状和耳谱误差上综合优于侧后两点 `.points`；若偏爱离散侧后定点包围，可在「空间调校 → 环境发送」把环境形态切为「侧后独立点声源」。若手动切换协方差模型为 v1/P2/APES 后想试「纯 DSP 相干中置」，可在「前方布局」切换前方中置/双音箱（比例 `next.centerAllocation`，手动开启时默认 0.35；开关本身默认关闭）。
- 预设不承诺兼容 0.18.1 之前的旧配置：反过来，旧版本文件里若残留已删字段或已删枚举字符串，在 0.18.1 中解码会被忽略或回退到新默认值，导入后请确认房间与路由面板显示符合预期再应用。


## 中心结像稳定专项（CTR-1 / CTR-2）说明

### 定位与适用场景

`CTR-1` / `CTR-2` 专为**中心幻像结像不稳（人声听起来左右游移、转头时中心漂离原方位）**而设，核心手段是开启纯 DSP 相干中置 L/C/R（把主声中稳定相干成分抽到 0° 独立点源 C，L' + C 严格互补闭合），配合接近 1× 的灵敏度与低延迟头动滤波链（默认开启头动追踪），在头位变化时把中心人声钉在正前方。它们也保留了对非中心声部的保真：输入预置在 ±6° / ±12° 的声源不会被强行吸附回 0°（输出仍在 ±6° / ±13° 附近）。

### 冻结后留出集（12 首未参与选参的居中主唱曲）与体检实测

选参仅用 Dev 12 首人声池（>350 组候选对比），参数冻结写入文件后才在 12 首留出曲 `V-H01…V-H12`（与 Dev 完全不重叠）上一次性验证，未按留出结果回头改参。

产品离线双耳体检（`SpatialBinauralLab`、HRTF HQ、`.centerLock` 目标，全部 `safetyGatePassed = true`）：

| 候选 | `.centerLock` / 外部化 / 保真分 | 静态中心偏角 (°) | 头位 -30°…+30° 锁定误差 RMS (°) | 动态转头漂移 RMS / P95 (°) | 宽度窄化 dB（`sideMidVsRefDb`） | 频谱误差 / 梳状 (dB) | 早场 / 晚场 IACC |
|---|---:|---:|---:|---:|---:|---:|---:|
| **CTR-1 · 人声钉心** | **73.26** / 65.57 / 75.46 | 0.189 | 2.52 | 4.70 / 8.26 | 1.00（−1.00） | 0.775 / 1.253 | 0.968 / 0.836 |
| **CTR-2 · 稳心宽场** | **75.96** / 72.66 / 73.84 | **0.128** | **1.81** | **4.59** / 8.78 | **0.46（−0.46）** | 1.206 / **0.892** | 0.966 / **0.431** |
| 同底座 pair（关 LCR，CTR-1 底座） | 69.74 / 63.03 / 73.59 | 0.384 | 3.50 | 4.51 / 8.73 | 1.66（−1.66） | 0.839 / 1.310 | 0.959 / 0.850 |
| 内置 FID-2（对照） | 52.66 / 55.06 / 63.61 | 0.318 | 3.32 | 21.81 / 40.46 | 2.03（−2.03） | 0.954 / 1.594 | 0.959 / 0.858 |
| 内置 EXT-1（sens=2 对照） | 48.88 / 60.80 / 62.52 | 0.584 | 6.55 | 20.83 / 44.54 | 1.04（−1.04） | 1.164 / 0.943 | 0.956 / 0.440 |

多探针压力测试（10 个探针：5 个 S/M = −12/−6/−2 dB 与换种子合成探针 + 5 个真实人声带 M 混去相关 S′ 含 ±4 dB 不对称侧向拉力的探针）：
- 干净对称合成探针静态偏角均值：CTR-1 **0.209°**、CTR-2 **0.174°**，比同底座 pair（0.317° / 0.309°）降低约 34–44%。
- 动态转头声像漂移 `measure` 均值在 30 / 60 / 100 Hz 三档传感器速率下：CTR-1 为 **8.05 / 7.95 / 7.90°**（关追踪 22.04°），CTR-2 为 **8.79 / 8.69 / 8.62°**（关追踪 22.01°）；纯追踪链跟随角误差在 60 Hz 仅 **0.40–0.41° RMS**（残余声像漂移主要来自多点源 HRTF 叠加的 ILD 非线性与侧向能量波动，不是追踪器滞后）。

### 宽度窄化实测与补偿机制

- **L/C/R 并不必然比 pair 窄**：不开启 LCR 的同底座 `pair` 在体检口径下自身已比参考窄 1.37–1.66 dB（P/A 把中置成分收回前方 pair 的代价）。若 LCR 配低 `sideSend` 会进一步窄化（早期候选测到 `centerWidthNarrowDb` 达 2.8–3.2 dB）；采用 **`.quad` 四声道环境床 + 高 `sideSend`（或干房保守 `sideSend` 配合其它比例）** 后，Holdout 12 首原曲在 `yaw=0` 的输出 S/M 相对同底座 pair **上升 +0.80 dB（CTR-1）/ +0.99 dB（CTR-2）**，双耳 IACC 反而下降 −0.019 / −0.028。
- **轻 Apple `smallRoom` 晚混响的作用**：主要降低晚场双耳相关性（CTR-2 `lateIacc` 0.431 vs CTR-1 0.836），提高环绕包裹比（`wrapAround` 0.10 → 0.255）与外部化得分（72.66 vs 65.57），而早场直达像 IACC 保持 ~0.966（不糊中心）；代价是整体耳谱误差高于干房 CTR-1（1.206 vs 0.775 dB）。因此想最干净选 `CTR-1`，想更宽包围选 `CTR-2`。

### 使用边界（如实说明）

- 当原曲/探针存在强左右不对称侧向干扰（一侧侧声比另一侧大 3–4 dB）时，所有方案（包括不开 LCR 的 pair）都会出现约 3–4° 量级的物理 ILD 偏移，LCR 不能消除这种真实侧向能量差带来的拉力。
- 在强侧向窄带合成探针（工况 A）上，LCR 自研耳谱/梳状误差高于 pair（人声带梳状 0.59–0.79 dB vs pair 0.08–0.44 dB）；但在产品默认体检语料上 CTR-1 频谱误差低于 pair、CTR-2 梳状残差低于 pair。两者口径不同已如实并列。
- 在线性相位 FIR 与 `CenterLockProbe` 测量中，多声源+混响环境下互相关 ITD 峰位非线性较强，本说明主表统一采用参考点源校准的 ILD 曲线测角并附带 ITD 参考。
