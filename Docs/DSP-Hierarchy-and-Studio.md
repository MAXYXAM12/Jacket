# Jacket DSP 逻辑层级与全新设置中心说明

适用版本：Jacket 0.17.0（`kimi` 分支）。本文是本次空间音频层级梳理与设置页重构的设计与核对文档。所有规则均可在源码与 `JacketChecks --spatial-lab-core` 中验证。

## 1. 为什么要厘清层级

0.16.4 的空间音频参数已经超过一百个，分散在「空间音频」最多 7 个分段页签、「参数预设」「升频与滤波」「电平与响度」「空间探针」等页面中。用户很难回答三个基本问题：

1. 我拖动这个滑块时，信号到底流过了哪几级？
2. 这个参数现在为什么不起作用（被总开关旁路、被布局回退、被另一个参数清零，还是只改存储不改当前 DSP）？
3. 参数之间怎样互相影响（例如调大某个滑块反而把某个处理关掉了）？

源码里这些规则是真实存在且彼此耦合的。例如：

- **`midSend` / `sideSend` 不是前方音量增益**：`ResidualRouting.route` 计算 `mGain = midSend * adaptiveAmbientBlend`、`sGain = sideSend * adaptiveAmbientBlend`，把分解残差 `y` 按中/侧比例缩放后送入环境总线，再用 `l = x - y_out` 重算前方。因此它们实际上是**送往环境的共同/差异成分比例**，未送出的 `(1 - g)` 部分全部留在前方。
- **总环境发送为 0 会改变整条处理链的含义**：本地离线 `adaptiveAmbientBlend == 0` 时 `hasPA == false`，完全跳过 STFT 分解与精修，前方直接复制干声，但 Jacket 房间仍可能作用于前方；而在外部实时输入中 `blend = 0` 仍然运行因果 STFT（带来 `N - H` 帧固定延迟），只是把环境输出乘成 0。
- **Mid 与 Side 同时为 0 不会旁路分解**：只要 `blend > 0`，分解和精修照常运行并消耗 CPU，只是环境总线静音、所有成分留在前方。
- **`primaryImagePreservation = 1` 会静默清零其它旋钮**：`SpatialPrepConfig` 中 `covarianceStrength = next.covarianceStrength * (1 - ip)`，`directionalFocus` 乘 `(1 - ip²)`，所以 `ip = 1` 时方向聚焦与目标协方差即使非零也输出 0。
- **Wiener P2 不读基础声像保真滑块**：P2 基础掩膜使用冻结曲线 `0.55 + 0.45*(1 - coherence)`，用户滑块只影响后续方向聚焦和发送级去相关。
- **模型版本与算法族不是一回事**：`classic`（PCA）与 `enhanced`（稳健 Wiener）忽略 `modelVersion`；PCA 不读瞬态/低频保护滑块；`effectiveModelVersion` 在 PHASE 下强制回退 `spatial-stack-v1`。
- **去相关只施加一次**：当 `ambient == .multiband` 且分频发送协方差开启时，`SpatialPrepConfig` 把残余级 `covarianceStrength` 搬到 `directionalSendCovariance` 并把残余级清零；非 v1 模型只能使用分频发送级。
- **独立中置强依赖 NMF**：`usesIndependentCenter` 要求协方差 P/A 激活、`next.independentCenter`、`next.nmfEnabled`、`centerAllocation > 0` 且非 PHASE。关掉 NMF，独立中置立即退回前方双音箱。
- **镜像房间的布局回退**：`rays` / `calibrated` 只在 `directStereo` 或 `adaptive` 生效，在 M/S 三路等布局下 `effectiveRoomEngine` 强制返回 `.apple`，但存储偏好保留。
- **Apple 内嵌房间与 Apple Reverb 的差异**：Jacket 内嵌 ER/LR 离线烘进各单声道声源缓冲，会随该声源一起过 HRTF；`.apple` 是 `AVAudioEnvironmentNode` 共享混响，只收前方源发送，且当 `next.lateEnabled == false` 时整个 Apple Reverb 关闭（`hasRoomSend` 变 false）。分频镜像（`.calibrated`）的早反射是带独立 EQ 的点源，晚场由 `LateField` 独立生成 `lateBed`（不进 Jacket `State.process` 的瞬态门控）。
- **PHASE 与外部输入是大面积强制覆盖区**：PHASE 强制 `.points` 环境路由、v1 分解、关五方向/独立中置/后级限幅/流式与渐进起播，输出锁定系统默认设备采样率，不支持 WAV 导出；外部实时输入强制关闭 NMF/WPE、五方向、独立中置、乐器辅助与多分辨率，统一跑 `OnlinePrimaryAmbient` v1 在线公式与 ±3000 ppm ASRC。
- **自定义 HRIR/BRIR 是“全替代”而非“叠加”**：生效时跳过 P/A、M/S、房间、镜像、距离滚降和 `SpatialHeadroom` 静态空间余量，直接对干声做固定头位四路卷积。
- **M/S 分频点在草稿与 DSP 中不同**：`normalize()` 各自独立夹范围、不互相改写；`SpatialPrepConfig` 才强制递增（`bass + 100`、`mid + 500`），所以草稿显示 4000 Hz 时实际 DSP 分界可能是 4500 Hz。

## 2. 统一 DSP 层级模型（L0–L10）

`Sources/JacketCore/SpatialDspHierarchy.swift` 把以上事实收敛为唯一事实源 `SpatialDspHierarchy.inspect(...)`，返回固定顺序的 11 个 `SpatialDspStageReport`。每个报告包含：

- `stageID` / `code`（L0–L10）/ `title` / `state`（`.active`、`.partial`、`.bypassed`、`.fallback`、`.unavailable`）；
- `summary`（当前实际在做什么的中文一句话摘要）、`flow`（该级的信号流向）；
- `warnings: [String]`（针对当前草稿的静态风险与强制覆盖提示）；
- `inactiveReasons: [String: String]`（**键不存在表示该参数此刻真正生效；键存在则给出未生效的具体原因**）。

```text
输入音频（本地解码 或 外部进程 Tap / BlackHole）
  │
  ▼
L0  解码与声道统一            SpatialLayout 拓扑决策；空间总开关关闭时旁路后续空间层
  │                         （自定义 HRIR/BRIR 在此分支替代 L3–L10 图路径）
  ▼
L1  升频与采样率转换          Jacket Float64 多相 FIR / Apple Mastering·Normal·MinimumPhase
  │                         （采样率族 2×/4×；PHASE 对齐系统默认设备时钟；实时仅 ±3000 ppm ASRC）
  ▼
L2  干声电平预处理            整曲 LUFS/TruePeak 测量 → 只衰减不提升的静态峰值余量 / 向下响度归一
  │                         （增益变化只在 gainDb < -0.0001 时乘入）
  ▼
L3  主声 / 环境分解（P/A）    仅 adaptive 且 blend > 0：协方差 v1 / Wiener P2 / APES / E4 / PCA / 稳健 Wiener
  │                         STFT → 环境模板 B(f) 学习 / 掩膜与保护 → 互补对 P + A = x
  ▼
L4  精修与乐器辅助            可选 NMF/EM、WPE（+ 持续音保护）、多分辨率、置信保护、E7 状态先验、
  │                         E3 跨窗连续、Music Understanding 人声/鼓/贝斯活动曲线（仅调发送比）
  ▼
L5  环境发送与分频            ResidualRouting（mGain/sGain 有效发送缩放，front = x − sentResidual）
  │                         → 中置抽取 allocate → 五方向 FrontPanner → Mapper（环境床/侧后点/四向/分频扩散）
  │                         （M/S 三路在此层做四段零相位 Side 分频；Crossfeed 在此层做一阶低通+延迟串音）
  ▼
L6  前方布局与几何            点声源总线位置（±sideAzimuthDeg / C / 内层 ±a/2）、基准半径、高度、
  │                         距离衰减参考距离与滚降系数、layoutAzimuths 每布局角度记忆
  ▼
L7  房间声学                  互斥四路：Jacket 内嵌 ER+LR（烘入各声源）/ Apple 共享 Reverb /
  │                         镜像 rays + Apple Reverb / 分频镜像 EQ 路径 + Jacket 或 8 向 FDN 独立晚场
  ▼
L8  双耳渲染                  AVAudioEnvironmentNode（HRTF HQ / Apple Auto）或 PHASE 引擎；
  │                         替代分支：自定义 HRIR/BRIR + 可选 HpTF 的四路 PartitionedFFTConvolver
  ▼
L9  头动与听者姿态（侧向作用于 L8） 不旋转声源世界坐标，只改 listener 姿态：
  │                         摄像头 Vision / AirPods CoreMotion / 系统托管 / 手动偏航
  │                         → yaw 符号校准 → One-Euro → 软/硬限位 → 短时预测 → 渲染器二次平滑 → 0.65 s 丢失回中
  ▼
L10 余量与后级限幅            SpatialHeadroom 静态保守余量（乘 environment.outputVolume，位于 HRTF 前）
                            → applyOutputGain 镜像功率补偿 → 可选 Apple Peak Limiter（或自定义联动限幅）
                            → mainMixerNode → 绑定所选设备的 AUHAL（Hog / 硬件音量 / 节点音量）
                            → 输出 DAC
```

### 0.18.0 界面与路由精简补充

- **侧栏结构**：在「空间与测量」组内「空间调校」之下新增独立页面 **「双耳与头动」**（id `binaural`）。
  - 「空间调校」页只渲染 **L3–L7** 五层（分解、精修、环境发送、前方布局、房间）。L0（解码/拓扑起播）、L1（升频）、L2（干声电平）、L10（后级余量与限幅）卡片在空间调校页直接移除；升频与滤波、输出与电平分别在 `src`、`output` 独立页调整。`inspect` 底层仍返回完整 11 层报告供链路图、体检与测试使用。
  - 「双耳与头动」页渲染 **L8**（双耳渲染）与 **L9**（头动与听者姿态）两层。简洁层拆分为独立的「双耳渲染」卡与「头动与听者姿态」卡（空间调校简洁层原先合并的房间+后端+头位卡也拆开，房间卡只留空间感混响，后端与头位卡移入新页）。两页共用 `SpatialStudioView` 的 `scope` 模式与同一个 `SpatialDraftStore`，底部草稿栏在 `spatial` 与 `binaural` 页都常驻可应用。
  - 搜索路由：`isGlobalDSP` 升频键跳 `src`、电平/限幅键跳 `output`；`binauralRender` 与 `headTracking` 的非全局参数以及旧 `.renderer`/`.pose` 面板搜索命中统一跳 `binaural` 页对应锚点。
  - 简洁层分解模型选择器扩充为 5 个常规模型（协方差 v1、Wiener P2、APES、稳健 Wiener `enhanced`、经典 PCA `classic`），4 个内置精选预设所用模型均可在简洁层直接选中显示。

### 0.18.0 实测精简补充

在 0.17.1 的 11 层结构与 103 项参数目录基础上，0.18.0 根据真实曲库开发/留出集全链路测试做了以下收口（参数目录键不删，保证搜索、旧预设与 `inactiveReasons` 索引完整）：

- **环境路由 `selectableRoutes`** 精简为 `[.quad, .points, .diffuse]`：四声道环绕环境床（真 4ch Quad 格式）、侧后独立点声源、四向扩散（可配 `parametricScene`）。`.bed`（双声道环境床）实际把 `y_sent` 固定在正前 ±30° 立体声床，`frontAngle = sideAzimuthDeg = 30°` 时与主声 `l = x − y_sent` 在耳中同位相加，`l + y_sent = x` 把 P/A 100% 抵消成纯直通（实测 PCM SNR 140.6 dB）；`.multiband` 被 `.diffuse + parametricScene` 支配。两者均保留解码兼容并在 UI 标注“旧预设保留”。
- **`canUseParametricScene`** 收窄为 `hasPA && !usesPhase && effectiveAmbient == .diffuse`：E6 只在四向扩散上有稳定收益，五方向开启反而拉低耳谱与中央保真（收窄后五方向不再走 E6）。
- **精修 `selectableRefinements`** 精简为 `[.off, .nmf]`，WPE / combined 仅兼容旧预设；LCR 独立中置与 L4 并排 NMF/WPE 原始开关收专家层；E7、多分辨率、协方差去相关、联动湿声预算（安全阀）均在专家层。
- **宏观与 canonical 存储**：`adaptiveAmbientBlend` 只以 `blend*midSend`、`blend*sideSend` 生效（已 bit-exact 验证），界面统一存 `blend = 1` 并独立编辑两个有效发送。
- **渲染后端**：`Apple Auto` 与 `HRTF HQ` 离线逐样本等价（`maxAbsDiff = 0`），常规后端选择器只给 `HRTF HQ`（及 PHASE 入口）；`peakProtection` 关闭按纯线性输出处理，Core Audio 后级衰减承担 >0 dBTP 余量。

### 头动的精确入口

Jacket 从不移动虚拟声源的世界坐标。自动/手动/系统姿态全部通过改变 `listenerAngularOrientation`（或原生 `isListenerHeadTrackingEnabled`）实现；正 yaw 表示物理向右转头，固定世界方位为 `W` 的声源在头向 `yaw` 时的相对方位是 `W - yaw`。离线 WAV 导出强制 `trackingEnabled = false`，若开启 `manualYawEnabled` 则把 `manualYawDeg` 作为固定偏航烘入导出。

### 参数目录

`SpatialDspHierarchy.parameterCatalog` 收录 103 个参数键，每条包含：

- `key`（稳定标识，如 `primaryImagePreservation`、`next.ambientAngle`、`peakProtection`）；
- `title`（通俗中文名）与 `technical`（术语/英文原名，如 `协方差矩阵/标量 Wiener 混合`）；
- 所属 `stage`（L0–L10）与最低展示层级 `tier`（简洁 / 进阶 / 专家）；
- `plainEffect`（通俗作用）、`interaction`（与其它旋钮的耦合规则）、`minValue`/`maxValue`/`unit`；
- `isGlobalDSP`（存在 `AudioPlayer` 上的升频/电平参数还是 `SpatialSettings` 上）。

## 3. 静态参数体检（零渲染、即时运行）

`SpatialPresetLinter.check(...)` 不渲染任何音频即可给出结构化 `SpatialStaticCheck` 列表（`.pass` / `.info` / `.warning` / `.error`），覆盖上节全部常见陷阱，并为每条给出 `suggestion` 处理建议。`SpatialPresetLinter.repairCommonTraps` 提供非破坏性的常见陷阱修复（恢复 P/A 非零发送、恢复独立中置所需的 NMF、把 `ip = 1` 降到可恢复聚焦/去相关的范围、避免峰值余量与限幅双关）。

这些检查在三个地方共用同一份逻辑：「声音主页」静态健康条、「空间调校」层级卡内警告与一键修复、「探针与评测 → 体检与对比」静态体检区。

## 4. 全新设置信息架构

设置窗口从旧的 10 个碎片页面 + 最多 7 个空间分段页签，重组为按用户任务划分的 4 组 10 项（`SettingsNavItem` 位于 `Sources/JacketCore/SettingsNavigationCore.swift`）：

| 分组 | 新页面（ID） | 作用 | 兼容的旧 ID |
| --- | --- | --- | --- |
| 聆听 | 声音主页 `home` | 默认首页。4 张一键听感目标卡（原声直通 / 宽场外部化 / 保真还原 / 沉浸包围）、5 个宏观听感旋钮、L0–L10 实时生效链路透视、静态健康提示 | 新页面 |
| 聆听 | 参数预设 `presets` | 顶部内置精选预设（打包在 `.app/Contents/Resources/Presets`），下方我的预设库（保留损坏备份恢复、同名编号、确认框差异与安全警告）；新增「载入草稿」与导出 | `presets` |
| 空间与测量 | 空间调校 `spatial` | 原「空间音频」彻底重做：**简洁 / 进阶 / 专家**三层视图 + 11 层状态卡 + 参数级搜索直达与未生效原因说明 | `advanced` |
| 空间与测量 | 探针与评测 `lab` | 原「空间探针」扩展升级：**体检与对比 / 统筹寻优 / 方向与标定 / 链路检查** | `probe` |
| 设备与信号 | 输出与电平 `output` | 合并旧「输出设备」与「电平与响度」，一个页面看清三道增益/保护级与「应用到当前曲目」按钮 | `basic`、`levels`（`levels` 自动定位到电平卡） |
| 设备与信号 | 升频与滤波 `src` | 顶部 4 个一键质量预设卡（原采样率直通 / 均衡 2× FIR / 极致保真 2× FIR / Apple Mastering 2×），保留下方全部滤波器参数与实测频响/相位/冲激图 | `src` |
| 设备与信号 | 外部输入 `live` | 保留原 `LiveInputView`，顶部新增实时能力限制说明与草稿提示 | `live` |
| 系统 | 播放诊断 `status` / 外观 `appearance` / 关于 `about` | 原功能保留 | 同名 |

### 统一的空间草稿模型

旧版把草稿藏在 `SpatialSettingsView` 私有 `@State` 里，同时部分控件绕过草稿直接写 `player`、标定按钮在草稿脏时禁用、预设页遇草稿只能报错。

新版用共享的 `SpatialDraftStore`（由 `SettingsView` 持有，跨页面切换存活）统一管理空间草稿：

- `draft` 是普通 `SpatialSettings` 结构体，`dirty` 即 `draft != player.spatialSettings`；
- 底部常驻草稿栏明确写出本次应用属于哪一类：`player.changeForDraft(draft)` 的 `.live`（实时参数立即生效）/ `.graph`（复用已准备 PCM，只重连渲染器）/ `.audio`（重新准备当前曲目，保留进度与暂停状态），并提示外部输入运行中需重启输入；
- 「撤销」「应用更改（⌘↩）」始终可用；预设页和探针页遇到脏草稿不再死锁，而是提供「载入草稿」（替换草稿并去空间调校预览）或「撤销草稿」入口；
- 头动校准按钮直接作用于 `player` 采集与渲染器（设备校准本就属于本机即时状态），并只把 yaw 校准字段同步回草稿，**不覆盖用户其它未应用草稿字段**；
- 探针方向扫描与体检/寻优默认读取**当前草稿**（不应用也能测），候选优化结果只「写入空间草稿」，必须由用户确认后点「应用更改」才影响播放；全局升频/电平参数与旧版一致直接写 `player` 偏好，并在行内明确标注「全局」与「应用到当前曲目」。

### 空间调校的三层视图

- **简洁**：只显示当前布局真正消费的核心控件（自适应下为音箱夹角、声像保真、有效 Mid/Side 环境发送比例、环境形态/角度、房间开关/尺度/发送、渲染后端、头动三态；M/S、Crossfeed 各有自己的精简核心卡），不显示一堆灰掉的无关滑块。底部提供「恢复当前方案默认参数」与「载入 P/A 参考配置」。
- **进阶**：按 L0–L10 信号流分组成可折叠层级卡。每张卡顶部有层级编号、状态胶囊、`summary`（此刻实际做什么）和 `flow`（输入→处理→输出），卡内显示该层关键参数；未生效参数保留并灰显时一定附带 `inactiveReasons` 中的具体原因与常见一键满足按钮。嵌入原拓扑图 `SpatialStage`、M/S Side 频响曲线 `SideResponsePreview`、房间早反射 `EarlyReflectionPreview` 和晚混响衰减 `RoomDecayPreview`。
- **专家**：显式按 **L0–L10 层级**排列全部 103 个参数（含实验开关、One-Euro 滤波、方向符号、内部比值 `midSend/sideSend` 等），左侧/顶部提供「跳到层级」菜单；所有控件都经过 `normalize()` 与 `SpatialPrepConfig` 同一事实源解释，界面文案修正了旧版的路径漂移（例如扩散参数已迁到环境发送层，不再标成旧「声场」路径）。

所有 `parameterCatalog` 中的键在专家层都有 1:1 控件绑定（已用脚本核对 103/103 覆盖）。

### 全文搜索与锚点跳转

侧栏搜索统一调用 `SettingsSearchEngine.search(_:)`，不再只匹配 8 个面板关键词。索引覆盖：

- 10 个顶层页面名称与关键词；
- 探针中心 5 个功能落点（体检、寻优、方向、标定、链路检查）；
- 声音主页目标卡与宏观旋钮；
- 全部 103 个参数（同时匹配通俗中文名、英文/技术名、层级名、效果说明与关键词；词间 AND、大小写不敏感）。

结果按精确标题匹配 > 前缀 > 子串 > 仅关键词排序。点击结果（或回车跳第一条）时：

1. `pageID` 自动把 legacy 页 ID 归一到新页（`advanced → spatial`、`probe → lab`、`basic/levels → output`）；
2. 若目标是空间参数，`SpatialStudioView.applyAnchor` 自动选择**能实际渲染该控件的最低层级**（避免把用户扔到不显示该行的页面），强制展开所属层级卡，用 `ScrollViewReader` 滚到 `.id("param:<key>")` 并高亮边框约 3.5 秒；
3. 全局升频/电平参数自动路由到 `src` 或 `output` 页对应行；
4. 若参数因当前草稿布局未激活，行内同时显示 `inactiveReasons` 原因，不会静默隐藏。

## 5. 宏观听感旋钮（`SpatialMacroControls`）

宏观旋钮不新增存储字段，只把已有参数按文档化曲线映射，写入前统一 `normalize()`：

| 旋钮 | 自适应方案映射 | 其它布局映射 | 关键保护 |
| --- | --- | --- | --- |
| 声场外化与宽度 `width` | 联动 `sideAzimuthDeg`（24→46°）、`ambientAngle`（105→145°）、有效 Side 环境发送（0.30→0.90），必要时抬升 `blend` | M/S：音箱角 + 中/上 Side 增益；Crossfeed：串音电平；其它：音箱角 | 永不因调宽度把 `blend` 掉到 0 而意外旁路 P/A |
| 主体聚焦与清晰度 `focus` | v1/APES 联动 `primaryImagePreservation`（0.12→0.80）与有效 Mid/Side 发送；P2 联动有效发送与方向聚焦 | M/S：Mid 总电平与 Side 能量 | 使用 `setEffectiveAmbient*` 保持两路有效值互不干扰；`ip` 夹在 ≤0.95 不触发 `ip=1` 清零 |
| 环境包围量 `ambience` | 等比调整总环境发送 `adaptiveAmbientBlend`，保持当前 `next.midSend`/`next.sideSend` 配比 | 非自适应布局显示不可用原因 | 大于 0 的目标夹在 ≥0.02，避免从非零直接归零时无提示旁路分解 |
| 房间湿润感 `roomWet` | 0 关闭房间；>0 开启房间并联动 `sideReverbBlend`、早反射/晚混响电平 | 房间不支持布局显示不可用原因 | 晚场电平上限受控，避免满量程湿声 |
| 低频紧实度 `bassTightness` | `primaryBassProtection` | M/S：开启低频单声道并映射 `bassMonoHz`（40→300 Hz） | 只在对应布局生效 |

## 6. 旧功能迁移与源码索引

- 全部旧一级页 ID 和搜索词兼容（`SettingsNavItem.canonicalPageID`），UserDefaults 的 `"jacket.settings.page"` 打开时自动迁移为新 canonical ID；空间设置本体 `SpatialSettings` 的 Codable schema、默认值迁移、`ListeningPreset` v1 导入导出规则完全未改，旧预设与现有用户配置可直接使用。
- 核心逻辑文件（`JacketCore`，可被 `JacketChecks` 直接测试）：
  - `SpatialDspHierarchy.swift`：11 层状态计算、103 参数目录、静态体检与陷阱修复；
  - `SpatialMacroControls.swift`：5 个宏观旋钮的读写映射；
  - `SettingsNavigationCore.swift`：新页面模型、旧 ID 迁移、全文搜索引擎。
- 界面文件（`Sources/Jacket/`）：
  - `SettingsView.swift`（外壳、侧栏搜索、草稿栏）、`SpatialDraftStore.swift`（共享草稿与导航请求）、`SoundHomeView.swift`（主页与一键目标）、`SpatialSettingsView.swift`（`SpatialStudioView` 三层调校台）、`SpatialProbeView.swift`（探针会话与方向/标定）、`SpatialLabCenterView.swift`（体检、寻优、链路检查）、`ListeningPresetView.swift` + `BundledPresets.swift`（内置预设与预设库安全）、`BasicSettingsView.swift`（输出与电平、SRC、诊断、外观、关于）、`SettingsComponents.swift`（统一卡片、开关行、滑块行与评分条）、`SnapshotRenderer.swift` + `JacketApp.swift`（Release 可用的 `--settings-fixture` 离屏快照）。
