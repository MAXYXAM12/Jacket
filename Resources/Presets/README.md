# Jacket 0.18.1 内置精选预设（6 个）

本目录包含 6 个精选 `.json` 预设（2 外部化 `EXT` + 2 保真 `FID` + 2 中心结像稳定 `CTR`）。App 内「参数预设」页可一键应用、载入空间草稿或导出，DMG 根目录 `精选预设/` 内附相同文件。源码目录只放预设 JSON 与本说明。

适用版本：`0.18.1 (95)`。四个预设均为便携 canonical JSON，采用 `adaptive`（自适应空间增强 / P/A）布局、`HRTF HQ` 双耳后端与纯线性电平输出，不含已删除的 Music Understanding 乐器引导、NMF/WPE 精修或旧多分辨率/E7/E4 键。应用预设时保留你的本机头动偏航校准；本机偏航方向校准字段（`yawOverride(for:)` 对应项）属于活着的校准功能，预设本身不带个人校准值。

## 4 个预设最新配置总表

| 预设文件 | 方向 | 分解算法模型 | 环境路由与有效发送 | 前方配置 | 房间真实参数 | 升频与峰值/限幅策略 |
| --- | --- | --- | --- | --- | --- | --- |
| `EXT-1.json`（EXT-1 · 稳健环绕外部化） | 外部化 | 稳健 Wiener（`primaryAmbientAlgorithm = enhanced`） | 四声道环境床 `.quad`（`next.ambient = 四声道环境床`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.4`、`next.sideSend = 1`（有效 Mid 0.40 / Side 1.00）；`ambientAngle = 115°` | 自适应前角 `sideAzimuthDeg = 32°`（±32°）；未开相干中置 | **轻 Apple Reverb**：`next.room = "Apple Reverb"`、`erPreset = smallRoom`、`sideReverbBlend = 0.12`、`lateLevelDb = -24`、`next.lateEnabled = true`；`erEnabled = true`、`adaptiveRoom = true`（JSON 另有 `earlyLevelDb = -20`、`centerReverbBlend = 0.12`） | Jacket 2× Halfband 线性相位升频（`upsampling = true`、`converter = jacket`、`factor = 2`，截止 19 kHz / 阻带 140 dB / 纹波 0.01 dB）；`peakProtection = false`、`normalization = false`、`outputLimiter = false` 纯线性 |
| `EXT-2.json`（EXT-2 · P2 清透宽场） | 外部化 | Wiener P2（`primaryAmbientAlgorithm = covarianceModel`、`modelVersion = pa-param-wiener-v1`） | 四声道环境床 `.quad`；`adaptiveAmbientBlend = 1`；`next.midSend = 0.35`、`next.sideSend = 0.95`（有效 Mid 0.35 / Side 0.95）；`ambientAngle = 115°` | 自适应前角 `sideAzimuthDeg = 30°`（±30°）；未开相干中置 | **同 EXT-1 的轻 Apple Reverb**：`Apple Reverb` / `smallRoom` / `sideReverbBlend = 0.12` / `lateLevelDb = -24` / `next.lateEnabled = true`，`erEnabled = true`、`adaptiveRoom = true` | 同 EXT-1（Jacket 2× Halfband FIR；关闭整曲峰值余量、响度归一与后级限幅） |
| `FID-1.json`（FID-1 · 经典 PCA 保真） | 保真 | 经典 PCA（`primaryAmbientAlgorithm = classic`） | 四向扩散 `.diffuse`（`next.ambient = 四向扩散`）+ 参数声源映射（`experiments.parametricScene = true`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.12`、`next.sideSend = 0.3`（极低发送） | 自适应前角 `sideAzimuthDeg = 30°`（±30°） | **干房关闭**：`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`、`centerReverbBlend = 0`（`next.room` 存储字段虽保留默认 `"Apple Reverb"`，但开关关闭不生效） | 原生采样率（`upsampling = false`，不升频）；`peakProtection = false`、`normalization = false`、`outputLimiter = false` 纯线性 |
| `FID-2.json`（FID-2 · v1 置信保真） | 保真 | 协方差 v1（`primaryAmbientAlgorithm = covarianceModel`、`modelVersion = spatial-stack-v1`）+ 主声置信保护（`next.protectConfidence = true`） | 四向扩散 `.diffuse` + 参数声源映射（`experiments.parametricScene = true`）；`adaptiveAmbientBlend = 1`；`next.midSend = 0.12`、`next.sideSend = 0.3`（极低发送） | 自适应前角 `sideAzimuthDeg = 30°`（±30°） | **干房关闭**：`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`、`centerReverbBlend = 0` | 原生采样率（`upsampling = false`，不升频）；关闭整曲峰值余量、响度归一与后级限幅 |
| `CTR-1.json`（CTR-1 · 人声钉心） | 中心结像稳定 | 协方差 v1（`modelVersion = spatial-stack-v1`）+ **纯 DSP 相干中置 L/C/R**（`next.lcrEnabled = true`、`lcrAmount = 0.22`） | 四声道环境床 `.quad`（`next.ambient = 四声道环境床`），保守环境发送 `midSend = 0.08`、`sideSend = 0.35`；`adaptiveAmbientBlend = 1` | 前方张角 `sideAzimuthDeg = 30°`、`speakerRadiusMeters = 1.8` | **干房关闭**（`erEnabled = false`、`next.adaptiveRoom = false`、`sideReverbBlend = 0`） | 默认不升频（`upsampling = false`）；纯线性（`peakProtection/normalization/outputLimiter = false`） |
| `CTR-2.json`（CTR-2 · 稳心宽场） | 中心结像稳定（偏宽场） | 协方差 v1 + **纯 DSP 相干中置 L/C/R**（`lcrEnabled = true`、`lcrAmount = 0.26`） | 四声道环境床 `.quad` + **高侧向发送补偿宽度**（`sideSend = 1.0`、`midSend = 0.15`） | 前方张角 `sideAzimuthDeg = 28°`、`speakerRadiusMeters = 1.5` | **轻 Apple 房间开启**（`Apple Reverb`、`smallRoom`、`sideReverbBlend = 0.12`、`lateLevelDb = -26`、`noTail` 缺省即晚混响开启、`adaptiveRoom = true`） | 默认不升频（`upsampling = false`）；纯线性（`peakProtection/normalization/outputLimiter = false`） |

头动与灵敏度默认策略：
- 两款外部化预设 `EXT-1` / `EXT-2` **默认开启头动追踪**（`trackingEnabled = true`、`manualYawEnabled = false`），来源 `visionCamera`（摄像头 Vision 人脸），**灵敏度 `sensitivity = 2.0`**（`smoothing = 0.2`）——强调大幅度转头的空间牵引感，相应代价是固定点世界锁定误差较大。
- 两款中心结像稳定预设 `CTR-1` / `CTR-2` **同样默认开启头动追踪**，但为「转头时声像钉在房间原位不漂」优化：**灵敏度接近 1 倍**（CTR-1 为 `0.99`、CTR-2 为 `0.98`，补偿预测轻微前冲），配快响应低延迟滤波链（`smoothing = 0.85`、`oneEuroMinCutoff = 7.0`、`oneEuroBeta` 0.10 / 0.12、`next.predictionMS` 35、`maxYawDeg = 60`）。实测纯追踪链角度误差在 60 Hz 仅 ~0.40° RMS（默认滤波为 4.19°，`sens=2` 即使调好滤波仍约 18°）。
- 两款保真预设 `FID-1` / `FID-2` 保持 `trackingEnabled = false`（固定正前保干声结像）。
- 首次开启摄像头追踪若系统请求权限请允许；也可在「双耳与头动 → 头动追踪」把来源切为耳机传感器或关闭追踪。

其它共同默认项：4 个预设 `spatial.enabled = true`、`layout = .adaptive`、`primaryStatisticalShrinkage = 0.3`、`maxYawDeg = 60`、`smoothing = 0.2`。环境路由只使用当前保留的 `.quad` 与 `.diffuse`（不再使用已删除的 `.bed`、`.multiband`）；房间引擎只使用保留的 `Apple Reverb`（FID 虽存字符串但关房间）。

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

四个预设统一采用**纯线性输出**（`peakProtection = false`、`normalization = false`、`spatial.outputLimiter = false`），原因和边界如下：

- **依赖 Jacket 之后充足的 Core Audio 数字衰减**：预设假定 Jacket 输出的信号进入你的 Core Audio 后级（系统音量、DAC 数字增益或外部衰减链）时已有充足数字衰减余量，因此不在 Jacket 内部做整曲峰值余量扫描或后级限幅，避免额外增益级或压缩改变瞬态与相干性。
- **真峰值仅作展示、不作安全门**：设置界面与诊断里显示的真峰值（dBTP）读数只是观测参考，本版本不把它当作触发自动保护或判定预设“安全”的门禁条件；预设表中的「安全率 100%」是历史评测中对应的样本阈值统计口径，不表示播放链路自动限幅保护开启。
- **何时手动打开保护**：如果你把 Jacket 直接推到没有后级数字衰减的全音量 DAC/功放，或听到削波风险，请到「设置 → 输出与电平」手动打开「整曲峰值余量」（会扫描整曲并可能静态整体衰减）或「双耳后级限幅」（`outputLimiter` 开关就在该页「数字电平与响度管理」卡内）。`ceilingDB` 存储值为 `-1` dB，但 `peakProtection = false` 时不生效。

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
