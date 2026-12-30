# Jacket 0.17.1（`kimi` 分支，Build 91）开发与验证工作报告

- **项目仓库**：`MAXYXAM12/Jacket`（基于 `main` 最新提交 `3cc11de`，0.16.4 build 81）
- **分支**：`kimi`（远端地址：`https://github.com/MAXYXAM12/Jacket/tree/kimi`）
- **可直接测试的本地 DMG**：`/Users/max/Desktop/Jacket-Kimi Code/Jacket-0.17.1.dmg`（大小约 9.6 MB，临时签名 ad-hoc，未经 Apple 公证）
  - DMG 的 SHA-256：`869fd869c19870a2c7afd5b9bd5c41641aa36adcfec14214f965dbc4b76a6606`
  - 同名校验文件与预设压缩包位于仓库 `dist/`（`Jacket-0.17.1.dmg.sha256`、`Jacket-0.17.1-Presets.zip`）。
- **源码预设**：仓库 `Resources/Presets/*.json`（App 内已打包进 `Contents/Resources/Presets`，DMG 根目录也另附「精选预设」文件夹）。

## 一、交付内容速览

| 需求 | 交付结果 | 入口 / 位置 |
| --- | --- | --- |
| 1. 厘清 DSP 逻辑层级、彻底推翻重做设置页 | 梳理出 L0–L10 共 11 级统一模型与 103 项参数目录，重做为「声音主页 + 三层空间调校（简洁/进阶/专家）+ 全文参数搜索 + 统一草稿」 | 「设置 → 声音主页 / 空间调校 / 探针与评测 / 输出与电平」；代码 `SpatialDspHierarchy.swift` 与重做后的 `Sources/Jacket` 设置视图 |
| 2. 建设空间探针等评价检验机制，反过来统筹算法与参数 | 新增「体检与对比」与「统筹寻优」，与原有「方向与标定」「链路检查」整合为 4 页签探针中心；实现 P/A 分解真值指标、HRTF 基 NNLS 空间指标、离线 Apple 双耳渲染指标、硬安全门与留出验证闭环 | 「设置 → 探针与评测」；代码 `SpatialBenchmark.swift`、`SpatialBinauralLab.swift`、`SpatialOptimizer.swift`、`SpatialBenchCoordinator.swift` |
| 3. 外部化与算法/保真最优两类 JSON 预设 | 生成 **6 个 JSON 预设**（3 个外部化 `EXT-1..3`、3 个保真 `FID-1..3`），全部由寻优器在留出集验证通过后选出，随包内置并可单独分发 | `Resources/Presets/`、App「参数预设」顶部、DMG「精选预设」文件夹 |
| 交付 1：GitHub 上传 `kimi` 分支 | 本地与远端分支名均为 `kimi`，提交带项目要求的 DCO `Signed-off-by`，推送不触发发布工作流（`publish.yml` 只在 `main` 运行） | `https://github.com/MAXYXAM12/Jacket/tree/kimi` |
| 交付 2：工作报告 | 本文（同时放入分支 `Docs/Report-kimi.md` 与本地工作区根目录） | `Docs/Report-kimi.md` |
| 交付 3：本地 DMG | `Jacket-0.17.1.dmg`（已挂载验证签名校验、内置预设、启动实测） | `/Users/max/Desktop/Jacket-Kimi Code/Jacket-0.17.1.dmg` |

---

## 二、问题 1：DSP 逻辑层级厘清与设置页重做

### 2.1 原有 DSP 的真实层级与最容易误解的事实

通过逐文件追踪 `AudioPlayer` → `AudioPipeline` → `SpatialPreprocessor` → `SpatialRenderer` / `PhaseTransport` / `OfflineHRIRPlayback` → `AUHAL`，以及 `SpatialSettings` 的 `normalize()` 与 `SpatialPrepConfig` 归一逻辑，把空间处理收敛为 **11 个有序层级（L0–L10）**：

| 层级 | 名称 | 核心处理与输入输出 | 代码位置（JacketCore） |
| --- | --- | --- | --- |
| L0 | 解码与声道 | `SpatialLayout` 拓扑分支、总开关旁路；自定义 HRIR/BRIR 在此分流替代后续空间层 | `AudioPlayer.swift`、`SpatialPreprocessor.swift`、`OfflineHRIRPlayback.swift` |
| L1 | 升频 SRC | Jacket Float64 多相 FIR（Kaiser/EQ/Gaussian/Apodizing/Halfband）或 Apple SRC；采样率族 2×/4× 与非整数倍率回退规则 | `AudioPipeline.swift`、`FilterDesign.swift`、`AppleMastering.swift` |
| L2 | 干声静态电平 | 全曲 LUFS/真峰测量 → 只衰减不提升的峰值余量与向下响度归一（纯静态标量，不压缩动态） | `AudioPipeline.swift`、`DSPProcessor.swift` |
| L3 | P/A 分解 | 协方差 v1 / Wiener P2 / APES / E4 后验 / PCA / 稳健 Wiener；互补关系 `P + A = x` | `SpatialPreprocessor.swift`、`ModelPrimaryAmbientProcessor.swift` 等 |
| L4 | 精修与乐器辅助 | C++ NMF/EM 与 WPE（可选持续音保护）、多分辨率、置信保护、E7 状态先验、E3 跨窗、Music Understanding 曲线（只调发送比） | `MusicGuidance.swift`、`Refine.inc`、`SpatialAnalysis14.swift` |
| L5 | 环境发送与分频 | `ResidualRouting` 中/侧有效发送缩放、中置抽取、五方向 `FrontPanner`、四形态 `Mapper` 与 `AdaptiveDiffusion`；M/S 四段零相位分频；Crossfeed 串音 | `MusicGuidance.swift`、`SpatialScene.swift`、`AdaptiveDiffusion.swift`、`CrossfeedProcessor.swift` |
| L6 | 前方布局与几何 | 点声源方位/距离/高度、参考距离与滚降、各布局角度记忆 | `SpatialLayoutPlan.swift`、`SpatialRenderer.swift` |
| L7 | 房间声学 | 四条互斥路径：Jacket 内嵌 ER+LR（烘入各声源随 HRTF 空间化）、Apple 共享混响（仅前方发送）、镜像 rays + Apple Reverb、分频镜像 EQ 点源 + 独立 Jacket 或 8 向 FDN 晚场 | `SpatialRoomProcessor.swift`、`DirectionalRoom.swift`、`SpatialRenderer.swift` |
| L8 | 双耳渲染 | `AVAudioEnvironmentNode`（HRTF HQ / Apple Auto）或 PHASE 引擎（回退 HRTF HQ）；替代分支为自定义 HRIR/BRIR 四路分块 FFT 卷积 | `SpatialRenderer.swift`、`PhaseTransport.swift`、`OfflineHRIRRenderer.swift` |
| L9 | 头动与听者姿态 | **不旋转声源世界坐标**，只改 listener 姿态：One-Euro → 软硬限位 → 短时偏航预测 → 渲染器二次平滑 → 0.65 s 姿态丢失回中；正 yaw 为向右转头，相对方位 = 世界方位 − yaw | `SpatialRenderer.swift`、`HeadPrediction.swift`、`FacePoseTracker.swift`、`HeadphoneMotionTracker.swift` |
| L10 | 余量与后级限幅 | `SpatialHeadroom` 保守静态余量（乘环境节点输出音量，在 HRTF 前）→ 镜像功率补偿输出增益 → 可选 Apple Peak Limiter（或自定义联动限幅）→ 硬件输出 | `SpatialHeadroom.swift`、`SpatialRenderer.swift`、`AudioPlayer.swift` |

在代码和测试中最容易踩坑、这次专门在界面上讲明白的耦合规则有：

- **交叉淡化而非分轨播放**：前方 = `输入 x − 送出环境 sentAmbient`，`mGain = midSend × blend`、`sGain = sideSend × blend` 决定多少估计残差送去环绕。调高 `midSend` 不是“中央更响”，而是把更多共同残余送进环境总线！
- **旁路与假运行**：`adaptiveAmbientBlend = 0` 在本地直接旁路 P/A（房间仍会作用于干声），但在实时输入中仍做 STFT 带来固定延迟；而 `Mid = Side = 0` 时不旁路分解、照常耗 CPU，只是环境总线静音。
- **静默清零链**：`声像保真 ip = 1` 会把方向聚焦（乘 `1 − ip²`）与残余级目标协方差（乘 `1 − ip`）同时清零；残余级与分频发送级去相关二选一，绝不叠加两次。
- **模型专属死滑块**：P2 的基础掩膜曲线冻结，声像保真滑块只影响下游聚焦/去相关；经典 PCA 不读瞬态/低频保护；`classic` 与 `enhanced` 忽略 `modelVersion`。
- **硬依赖与布局回退**：独立中置必须开 NMF/EM 且中置分配 > 0；镜像/分频镜像房间在 M/S 等布局下实际回退 `.apple`；PHASE 强制两点环境、v1 分解、关限幅/流式/五方向/独立中置、锁定系统默认设备时钟且禁止导出；实时输入强制关闭精修、独立中置/五方向、乐器辅助与多分辨率并统一跑在线 v1。
- **三套默认值并存**：解码兜底 `SpatialSettings()`（默认关空间、M/S 55°）、首次启动 `firstLaunchDefaults`（开自适应、`adaptiveReference`）、UI「恢复默认」`modeDefaults(layout)`，以及 Crossfeed 两套独立记忆参数。改其中一套不等于改另外两套，设置中需要明确显示当前生效来源。

### 2.2 为什么推翻旧设置页

旧版（0.16.4）已经有「按任务分组」和探针侧栏入口，但存在五个结构性问题：
1. **信息分散在多个一级页与最多 7 个分段页签之间**：空间、探针、预设、SRC、电平分在 5 个不同侧栏项里；自适应布局下一个界面同时暴露 `P/A 分解 / 声场 / 环境声 / 房间 / 渲染 / 头动` 七八个英文/缩写页签。
2. **术语误导**：`Mid · 共同成分`、`Side · 差异成分` 放在「环境声分配」里，用户极易理解成“加大中间人声”，实际是送往环境的比例；`erEnabled` 反相/多键同步、坐标系、分频点草稿与实际值不同步，都没有就地解释。
3. **死参数不可见原因**：灰掉的滑块或“偏好保留但实际回落”的组合只给一句笼统提示；旧版搜索最多跳到 8 个粗面板（如搜 `wpe` 到 P/A 页，搜不到具体滑块，也不判断参数是否在当前布局存在）。
4. **草稿语义混乱**：部分滑块 `live: true` 直接写播放器，部分进草稿；升频/电平立即写 UserDefaults 却需另点「应用到当前曲目」；草稿一脏，校准按钮禁用、预设页直接锁死报错；探针标定写草稿后跳到指定旧页。
5. **静态代码层面不可直接测试**：旧 `SettingsPage` 是 `private struct` 定义在 UI target 里，CI 的 `JacketChecks`（只链接 `JacketCore`）只能测 `SpatialSettingsPanel` 的 6 个关键词，侧栏搜索与导航跳转没有自动化测试覆盖。

### 2.3 新设置中心的完整设计

1. **新的 4 组 10 项侧栏导航**（完全重做 `SettingsView.swift`，旧页面 ID 自动映射）：
   - 聆听：**声音主页 `home`**（新默认首页）、**参数预设 `presets`**
   - 空间与测量：**空间调校 `spatial`**、**探针与评测 `lab`**
   - 设备与信号：**输出与电平 `output`**（合并旧 `basic`+`levels`）、**升频与滤波 `src`**（新增 4 张一键质量预设卡）、**外部输入 `live`**
   - 系统：**播放诊断 `status`**、**外观 `appearance`**、**关于 `about`**
2. **声音主页**（新默认落地页）：
   - 4 张一键目标卡：原声直通、宽场外部化（优先用内置 `EXT-1`）、保真还原（优先用 `FID-1`）、沉浸包围（优先用 `EXT-2`）。一键目标只改空间参数、保留本机升频/电平与偏航校准，点击即生效并显示「当前已启用」徽章。
   - 5 个宏观听感旋钮（`SpatialMacroControls`，不新增存储字段，纯映射到已有参数）：声场外化与宽度、主体聚焦与清晰度、环境包围量、房间湿润感、低频紧实度。每个旋钮显示当前百分比、左右端听感方向、当前联动了哪些底层环节，未激活时显示具体不可用原因。映射本身也写进代码保证不踩 `blend=0` 旁路或 `ip=1` 清零陷阱。
   - **L0–L10 实时生效链路透视**：每层显示绿/蓝/灰/橙状态点、编号、当前实际摘要（`SpatialDspHierarchy.inspect` 计算）与警告，点击任意一层跳到空间调校对应层级卡。
3. **空间调校（彻底替换旧 8 页签界面）**：
   - 顶部：空间音频总开关、带听感描述与运行时支持徽章（本地/导出/实时输入）的方案选择器、`简洁 / 进阶 / 专家` 三层切换、L0–L10 状态小灯条。
   - **简洁**：只显示当前布局真正用到的 6–12 个核心控件（自适应下为前角、分解模型三档通俗选择 + 优缺点一句话、有效 Mid/Side 环境发送比例、声像保真、环境形态/角度、房间开关与发送、后端、头动三态；Crossfeed 与 M/S 各有专属精简卡），配上 `SpatialStage` 俯视图和醒目的蓝色说明条：「两个『送入环境比例』不是增益：前方保留的是『输入 − 送出环境』剩下的部分」。
   - **进阶**：按 11 层 DSP 顺序组织成可折叠状态卡，每卡带状态胶囊、`summary`、`flow` 流向说明；保留 `SideResponsePreview`、`EarlyReflectionPreview`、`RoomDecayPreview`、自定义 HRIR 导入与一键满足条件、校准与预测。每个参数带一句通俗说明，未生效参数显示橙色原因行并附常见「一键满足条件」按钮。
   - **专家**：显式按 **L0–L10** 分组暴露全部 **103 个参数**（已用脚本核对 103/103 都有 1:1 控件绑定），提供「跳到层级」菜单。被其它参数清零的滑块（如 `ip=1` 下的目标协方差、关 WPE 下的持续音保护）在数值旁显示当前有效值和失效原因。
4. **统一空间草稿 `SpatialDraftStore`**：由 `SettingsView` 持有，跨页面切换不丢；底部固定草稿栏实时显示 `changeForDraft` 判定的改动代价（实时参数 / 只重连图 / 重新准备曲目）与快捷键 ⌘↩；预设页遇脏草稿不再报错锁死，而是提供「载入草稿（去预览微调）」或「撤销草稿」；头动校准按钮直接作用于本机设备并只把 yaw 校准字段同步回草稿，不覆盖其它草稿编辑。
5. **全文参数搜索与直达高亮**：搜索引擎 `SettingsSearchEngine` 移到 `JacketCore`，索引 10 页 + 探针功能落点 + 目标/宏观旋钮 + **全部 103 个参数**（通俗中文 + 英文/术语 + 效果说明，AND 多词匹配）。点击结果会自动选择**能真正渲染该参数的最合适层级**，展开父层卡、滚动到该行并用主题色边框高亮约 3.5 秒。已实测搜索 `expert:primaryImagePreservation` 精确落点高亮。
6. **同步更新的辅助页面**：
   - 「参数预设」新增顶部「内置精选预设」专区（读取 `Bundle.main/Resources/Presets`，开发模式自动回退仓库 `Resources/Presets`），每卡带方向徽标与专属说明，支持一键应用确认、载入草稿、导出 JSON、复制到个人库；**完整保留**原有预设库损坏时「先备份原始字节再恢复/重置」的安全机制与同名编号规则。
   - 「输出与电平」合并设备与电平并解释三道保护；「升频与滤波」新增原采样率 / 均衡 2× / 极致保真 2× / Apple Mastering 2× 四张一键质量卡，下方保留全部原滤波器参数与四宫格频响/群延迟/冲激实测曲线。
7. **文档与思维导图同步**：重写 `README.md` 相关段落、`Docs/Spatial-Probe.md` 入口、`Docs/Validation.md` 旧路径，并从 Core 的 103 项参数目录自动生成新版 `Docs/Jacket-Settings-Mindmap.html`（0.17 树形结构，带层级与简洁/进阶/专家标签）。

---

## 三、问题 2：建设评价检验机制并闭环统筹算法与参数

### 3.1 探针中心升级架构

「设置 → 探针与评测」现在是 4 个顶层页签：

- **体检与对比**：打开即见当前草稿的**静态参数体检**（零渲染即时计算，沿用 `SpatialPresetLinter`，常见陷阱可一键写入草稿修复）；勾选一个或多个候选（当前草稿、当前已应用、内置预设、我的预设库），运行**数字域体检**（独立 `JacketAnalyzer` 子进程离线渲染，不出声、不占耳机、不开摄像头）。输出目标总分排行榜、并排指标对比表（绿色高亮本组最优项）、六维彩色评分条与可展开的全部原始测量数据，支持导出体检报告 JSON 与预设 JSON。
- **统筹寻优**：选目标（外部化 · 宽场高分离 / 算法与保真最优 / 均衡日常聆听，可展开自定义五维权重）、预算（快速/标准/深入）、后端与采样率、是否锁定布局、允许布局、是否探索 NMF/WPE 精修、是否优选 SRC、是否开启 Apple 双耳复评。三步原理图明确告知用户「组合候选 → 多阶段筛选 → 留出集验证」，结果展示留出集徽章、基准分与差值、入围候选的「开发集得分 → 留出集得分」泛化落差、参数与基准逐项 diff，以及**只写草稿（不自动改播放）**、导出预设 JSON、应用完整预设等操作。
- **方向与标定**：完整保留 0.16.4 的方向扫描、模拟转头对照（同一世界方位 vs 同一相对方位的区别说明）、频响与高频凹陷、严格校验的扫描 JSON 导入导出、声像分配 ILD 反查、去相关 IACC 曲线和外部化房间网格「写入草稿」（现在写入共享草稿，不再隐式跳页）。
- **链路检查**：新增草稿 L0–L10 生效摘要、`SignalProbe` 分阶段能量与相关性明细表，保留 `SpatialAudit`（草稿变化自动丢弃过期结果）、五方向能量图和 Apple 72 点标准脉冲测试。

### 3.2 离线批量评测引擎与进程隔离

新增三个核心引擎模块和配套协调器：

- `SpatialBenchmark.swift`：固定种子真值合成素材（4 种混合场景 + 纯环境/纯干声纯度刺激 + 独立留出场景与角度）、分解器输出对提取、SDR/LSR/DSR/纯度/闭合指标、Stage 1 快速代理评分与缓存。
- `SpatialBinauralLab.swift`：完整 `SpatialChannels`（含 `lateBed` 独立晚场、镜像 rays、余量与限幅）经真实 `SpatialRenderer` 手动离线渲染（**没有用会漏掉 `lateBed` 的简化探针渲染路径**）；每进程缓存理想 HRTF HQ 双耳参考、13 向 HRTF 基 IR 与 Gram 矩阵，做快速 NNLS 方位分布投影。
- `SpatialOptimizer.swift`：有效基因搜索空间、离散结构模板、预算化三阶段漏斗、坐标模式搜索、SRC 实测选型与开发/冻结/留出验证。
- `SpatialBenchCoordinator.swift`：协调器 + 最多 4 个并行 worker 子进程池，原子写进度 JSON、worker 异常时进程内补测。实现中发现 macOS Foundation `Process` 默认把子进程放进各自进程组（PGID == 子 PID），单纯 `kill(-协调PID)` 会漏杀 worker 导致孤儿渲染进程继续跑——因此改为 `posix_spawn` 显式指定 PGID 为协调器进程组并自行 `waitpid` 回收；取消或超时时 `AppleWorker` 向整个进程组发 `SIGKILL`。**已做实测取消验证：后台取消与 `killpg` 后无任何残留 `probe-lab-worker` 进程**；6 组完整预设寻优全部跑完后同样检查确认零残留。

### 3.3 本次在评测方法上发现并修正的四个关键口径问题

这部分是保证「评分可信、寻优不跑偏」的核心工作——初版评分器直接跑参数搜索时给出了违反直觉的结果，我们没有硬用那些数字出预设，而是逐一查清信号与物理原因：

1. **把「交叉淡化后的前方」误当成「纯主声分轨」**：最初直接从 `SpatialPreprocessor` 取 `buffers` 和 `routed` 对 `pTrue/aTrue` 算 SDR，结果 v1 只有约 1.9 dB SDR、分离子分全为 0。查清后发现 Jacket 的前方 = `x − g·residual`，当有效发送 `g < 1` 时未送出的残余本来留在前方。修正为：用 `blend = midSend = sideSend = 1` 的提取副本（`Sender` 初始增益即为 1，无淡变斜坡，`route` 变恒等映射）读取**纯分解器互补输出对**（与直接调用分解器输出逐位一致），交叉淡化比例的效果交给端到端双耳指标评价并乘以有效发送完整度因子。这一修正还让 P/A 缓存与发送比解耦，大幅提升了缓存命中率。
2. **合成素材把 PAR 符号用反了**：最初场景设 `parDb = −3 dB`，而 `parDb` 定义是主声/环境功率比——这等于让环境声能量是前景干声的 2 倍，且初版环境噪声集中在低中频被低频保护合法留在前方，导致所有模型 SDR 都只有约 2 dB。改用宽带粉噪部分相干环境谱、正向 PAR（前景比环境响 +4～+7.5 dB）并裁去首尾预热窗后，测得 **v1 SDR 10.07 dB / LSR −14.08 dB，Wiener P2 SDR 12.20 dB / LSR −17.65 dB（主声入环境泄漏较 v1 略增约 1.75 dB），经典 PCA 8.85 dB**——与仓库 `Docs/PA-Comparison.md` 的公布结果高度一致，完成了基准外部效度验证。
3. **干声脉冲近静音尾窗的 IACC 假象**：无房间时 80–350 ms 脉冲尾窗能量近零，直接算 IACC 会返回 0，把纯干声伪装成“极度去相关、最外部化”。加入相对直达 −60 dB 的能量门限（低于门限置保守相干值 0.95），并混合连续音乐 IACC（`0.6 × IR + 0.4 × 音乐`），纯干声的外部化分回到应有的低位（38.7）。
4. **房间浑浊没扣结像与分离分，加上 NNLS 基频谱不匹配**：几何定位探针原本在无房间条件下测量，导致大混响双音箱 `imaging=100`、`sep=83`，靠高湿声把外部化总分刷到第一；`wrapAroundFraction` 最初用脉冲基直接拟合噪声源也产生频谱失配（Crossfeed 被误投到侧后方）。修正为：① `wrapAroundFraction` 改用独立 L/R 白噪声刺激经 MIMO 互相关恢复双耳 IR 后做时域基 NNLS 投影；② 引入 `musicIaccShift`（等响音乐的双耳 IACC 相对参考偏移）加入 `imaging` 与非 P/A `sep` 扣分。修正后重混响的音色保真从 48.7 起被真实反映、结像和分离同步扣分，其外部化总分降到合理水平，干声 vs 外化 vs 重混响三者区分度清晰（已写成回归断言）。

### 3.4 多维指标、安全门与权重设计

- **音色保真（loudness-matched）**：先用 BS.1770 `LoudnessMeter` 把候选纯标量缩放到参考响度（不做硬限幅、不削波），再算 1/6 倍频程频响平均/P90/最大绝对偏差、梳状残差、最深谱谷、宽带斜率误差、8–12 kHz 变化与高能瞬态窗 crest 损失；`truePeakDbTP` 在缩放前用 4 倍过采样真峰测量真实输出。
- **空间外部化与结像**：13 向 HRTF 基 NNLS 方位重心误差、`±15°` 聚焦能量占比、`|az| ≥ 45°` 环绕包裹占比、窗口 DRR/C80（DRR 以约 10 dB 适中区间为理想而非越高越好）与晚场 IACC。
- **硬安全门**：非有限采样 > 0、真峰 > +0.2 dBTP、P/A 互补闭合误差 > 1e-3、单声道抵消 `monoLossDb = 10·log10(1+ρ) < −18 dB`、静态 `.error` 冲突，任一触发即安全门失败，总分归 0，排行榜垫底并显示红标。
- **权重设计**：外部化目标权重为 `结像 0.26 / 外部化 0.28 / 分离 0.20 / 音色保真 0.20 / 稳定 0.06`——结像+分离+保真合计 **0.66**，确保它找的是用户要的「宽而探出头外、分离度高、透明清晰结像」，而不是湿漉漉的大混响。

### 3.5 统筹寻优协议与 SRC 实测选型

- **三阶段漏斗 + 留出验证**：
  - Stage 1 纯 CPU 初筛（快速 120 / 标准 320 / 深入 760 基础池规模）：P/A 按有效分解指纹缓存，线程内各自实例化处理器无共享状态竞争；均匀层流数道并行（寻优跑完后我们又把道数上限从 4 提升到 `min(8, 核数/2)` 并为 Stage 1 加了平滑进度回调）。
  - Stage 2 对多样性去重后的短名单跑完整真实双耳评测 + 至多 3 条独立链的坐标模式搜索（步长逐级减半，受软时间上限保护），由 4 个 worker 子进程并行渲染。
  - **冻结后才碰留出集**：冻结 5 个参数距离去重的入围者后，在未参与调参的留出集上复评入围者与基准（换种子、改声像角度、PAR 偏移 ±3 dB、定位探针角 +4.5°）。`heldOutConfirmed` 只有在留出集最佳入围者超过同口径留出基准且安全门通过时才为 true。
- **防无效基因空搜**：所有连续扰动基因都先经过 `SpatialDspHierarchy.inspect` 过滤，未激活参数不进入扰动向量（自检 122 项断言逐个验证基因活跃性）；发送一律用 `setEffectiveAmbient*` 精确逆映射。
- **SRC 实测选型**：对比 Jacket Kaiser 标准/高阻带/宽通带/最小相位/Halfband 2× 与 Apple Mastering/Normal/MinimumPhase 2×，实测通带纹波、FFT 阻带抑制、主瓣外振铃能量比（Apple SRC 用 1k/10kHz 增益差与 22 kHz 镜像抑制），按明文代价公式选择并写入预设 `ListeningPreset` 字段。所有实测数值都记录在每份寻优报告的 `methodNotes` 中。

---

## 四、问题 3：外部化与算法/保真最优 JSON 预设

### 4.1 六个预设的定位与参数组合

#### `EXT-1.json` —— EXT-1 · 通透宽场外部化
- **方向与定位**：外部化 · 日常首选
- **核心参数**：Wiener P2（`pa-param-wiener-v1`）分解，blend 0.95、有效 Mid/Side 环境发送 0.29/0.95，双声道世界坐标环境床；前方 ±26.5°、半径 3.03 m，极轻小房间 Apple Reverb（发送 0.129、晚混响 −32.8 dB）。
- **升频/滤波与电平**：Jacket 2× Halfband 线性相位多相 FIR（19 kHz/140 dB 结构）2× 升频 + 静态峰值余量；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：要头外宽声场，但把「人声居中透明、分离干净」放在最前。前端结像误差与等响频响误差都很小。

#### `EXT-2.json` —— EXT-2 · 侧后沉浸包围
- **方向与定位**：外部化 · 强头外包裹
- **核心参数**：Wiener P2 分解 + 分频扩散（第一对 ±120.8°）+ 分频镜像早反射与低电平独立 Jacket 晚混响（开启早晚联动湿声预算，晚混响 −33.4 dB）。前方 ±50°、扩散量 0.8。
- **升频/滤波与电平**：Jacket 2× Halfband 2× 升频 + 静态峰值余量；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：环绕包裹权重 `wrapAroundFraction` 达 0.822（对照干声双音箱 0.005），外部化子分 87.6 为六个预设最高，侧后包围感最明显。

#### `EXT-3.json` —— EXT-3 · 自然房间纵深
- **方向与定位**：外部化 · 房间边界与瞬态兼顾
- **核心参数**：Wiener P2 + 分频扩散（第一对 ±128.7°）+ 小房间 Apple Reverb（发送 0.25、电平 −35.4 dB），起音保护拉高到约 0.918，前角 ±40.4°。
- **升频/滤波与电平**：Jacket 2× Halfband 2× 升频 + 静态峰值余量；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：喜欢听出房间纵深边界，又不愿意牺牲鼓点与拨弦锐度时的折中（分离 88.8、外化 78.8）。

#### `FID-1.json` —— FID-1 · 算法保真最优
- **方向与定位**：保真 · 算法还原首选
- **核心参数**：Wiener P2 + ±98° 侧后独立点声源，关闭人工房间，总环境发送 0.50（有效 Mid 0.39 / Side 0.50），前角 ±38.9°，开启中央稳定与高频谱收缩 0.90。
- **升频/滤波与电平**：原生采样率直通（`upsampling = false`，SRC 实测零改动代价最低）+ 静态峰值余量；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：证明「用更强的算法分离残差、不开人工房间」可以比单纯直通更接近目标双耳参考（分离 86.6、音色保真 86.1）。

#### `FID-2.json` —— FID-2 · 温和交叉馈送
- **方向与定位**：保真 · 轻度耳机外推
- **核心参数**：独立 Crossfeed（不经过 HRTF 或房间）：−20 dB 对侧电平、0.405 ms 延迟、2302.6 Hz 一阶低通（比默认 −12 dB 串音轻得多）。
- **升频/滤波与电平**：原生采样率直通 + 静态峰值余量；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：只想稍微缓解硬偏乐器贴耳感、不愿改变立体声结构时选用；梳状残差 0.89 dB 为全部候选最低，保真分也高于纯关闭空间对照。

#### `FID-3.json` —— FID-3 · 精细解析还原
- **方向与定位**：保真 · 最低频响偏差
- **核心参数**：Wiener P2 + 低电平双声道环境床（总发送 0.76，有效 Mid 0.35 / Side 0.76），关闭人工房间，前角 ±37.5°。
- **升频/滤波与电平**：原生采样率直通 + 静态峰值余量；显式允许 NMF/WPE 探索后基础 P2 胜出；`peakProtection = true`、`ceilingDB = -1.0`、`normalization = false`、`outputLimiter = false`（用纯静态余量换零动态抽吸）。
- **为什么推荐它**：等响 1/6 倍频程频响误差仅 0.743 dB（六预设最低）、音色保真子分 89.3（最高），同时分离达 90.3。适合母带与器乐细节核对。

### 4.2 各预设的留出集验证（冻结后才评测，未参与调参）

| 预设 | 搜索目标权重侧重 | 留出集总分（该搜索权重） | 同口径留出基准分 | 提升 | `heldOutConfirmed` |
| --- | --- | ---: | ---: | ---: | --- |
| EXT-1 · 通透宽场外部化 | 外部化 | 76.97 | 62.38 | +14.59 | ✅ 是 |
| EXT-2 · 侧后沉浸包围 | 外部化 | 77.30 | 56.63 | +20.67 | ✅ 是 |
| EXT-3 · 自然房间纵深 | 外部化 | 73.99 | 64.95 | +9.04 | ✅ 是 |
| FID-1 · 算法保真最优 | 保真 | 78.49 | 70.14 | +8.35 | ✅ 是 |
| FID-2 · 温和交叉馈送 | 保真 | 62.05 | 51.09 | +10.96 | ✅ 是 |
| FID-3 · 精细解析还原 | 保真 | 81.69 | 67.74 | +13.95 | ✅ 是 |

### 4.3 统一口径横向终评（48 kHz · HRTF HQ · 同批离线测试）

为便于直接横向比较 6 个预设（它们各自搜索时的权重不同），最后另跑了一次统一 `scoreOnly` 终评，把 6 个最终 JSON 预设与 3 个对照基准放进同一批测试中：

| 预设 / 对照 | 外部化总分 | 保真总分 | 均衡总分 | 外部化 | 结像 | 分离 | 保真 | 稳定 | 频响误差(dB) ↓ | 平均 SDR(dB) ↑ | 晚场 IACC ↓ |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| EXT-1 · 通透宽场外部化 | 80.7 | 84.0 | 81.8 | 68 | 100 | 92 | 86 | 99 | 0.97 | 12.52 | 0.395 |
| EXT-2 · 侧后沉浸包围 | 81.4 | 76.9 | 79.9 | 88 | 100 | 85 | 74 | 100 | 1.95 | 11.66 | 0.452 |
| EXT-3 · 自然房间纵深 | 79.8 | 77.9 | 79.1 | 79 | 100 | 89 | 76 | 93 | 1.67 | 12.02 | 0.449 |
| FID-1 · 算法保真最优 | 74.3 | 81.2 | 76.7 | 51 | 100 | 87 | 86 | 100 | 1.25 | 12.49 | 0.845 |
| FID-2 · 温和交叉馈送 | 59.4 | 62.5 | 61.1 | 40 | 100 | 35 | 70 | 100 | 1.94 | — | 0.825 |
| FID-3 · 精细解析还原 | 74.1 | 83.7 | 77.4 | 43 | 100 | 90 | 89 | 100 | 0.74 | 12.60 | 0.802 |
| 对照 · 自适应参考默认参数 | 65.2 | 71.9 | 67.9 | 46 | 95 | 55 | 84 | 95 | 1.26 | 10.07 | 0.863 |
| 对照 · 干声双音箱 ±30° HRTF HQ | 67.1 | 75.7 | 70.2 | 39 | 96 | 74 | 84 | 96 | 0.99 | — | 0.857 |
| 对照 · 关闭空间直通 | 45.3 | 59.4 | 50.6 | 41 | 0 | 87 | 70 | 100 | 1.94 | — | 0.814 |

读表要点（也是这次实验最有意思的结论）：

1. **Wiener P2 是两套方向的共同主力模型，但下游路由完全不同**：在默认开发素材上 P2 凭借强环境提取拿到 `SDR ≈ 12.4–12.6 dB`（v1 默认只有 10.07 dB）与很高分离分（约 87–92）。外部化方向用 P2 搭配侧后环境路由与受控房间，把抽出的环境干净推向侧后方；保真方向则用 P2 + **关闭人工房间 + 原生采样率直通**把分解后的信号交给双耳图还原，取得最低频响误差。
2. **外部化三款都在留出集大幅胜出基准**：统一终评中 `EXT-1/2/3` 外部化总分（80.7 / 81.4 / 79.8）比默认自适应参考（65.2）和干声双音箱（67.1）高 13–16 分，分离子分 84.6–92.5（默认参考只有 55.2）。其中 `EXT-1` 在音色保真上也拿到了 85.7（高于干声双音箱的 83.5），最接近用户描述的「宽而探出头外、分离度高、透明清晰结像」；`EXT-2` 包裹最强但频响偏差（1.95 dB）相对高，适合氛围/现场类素材。
3. **保真方向的重要实验发现**：`FID-3` 在寻优时**允许**探索 NMF/WPE 精修和多种精修组合，但在留出集胜出的却是**未开精修、未开房间的 Wiener P2 基础分解**（NMF 对照候选 `v1·NMF` 只拿到约 75–76 分，低于 P2 干房的 81.7）——说明在本评测集上重型精修带来的相位/伪影代价超过了额外分离收益。同时 `FID` 的 SRC 实测选型选择了**原生采样率直通**（不做重采样重排的代价最小）。
4. **关于参考基准的诚实说明**：保真与频响指标以「声源在真实方位经干净 HRTF HQ 渲染」为参考，因此绕过 HRTF 的「关闭空间直通」基准（频响偏差 1.94 dB）反而与参考双耳频谱存在差异；这不能解读成「耳机上直通一定不如空间处理好听」，而是说明评测对齐的是双耳渲染还原度。

---

## 五、测试与验证

### 5.1 自动化与数值测试

- `Scripts/package.sh --dmg` 完整执行结果：`通过（exit 0）`，日志中 `PASS` 断言/套件行超过 213 条（打包脚本串行执行 26 项离线检查套件后再进行签名校验、HFS 元数据清理、DMG 生成与挂载 strict 签名校验）。
- 基线回归：改动前已在本机跑通 12 个主要基线套件（含真实 Spatial Mixer 72/72 脉冲渲染、P/A 消融、组合门控、Nextgen 模型等）作为对照；打包前 `package.sh` 的完整门禁覆盖 `--dsp-only`、`--apple-src`、`--release-101`、`--library-clock`、`--lrcself`、`--webdsp`、`--live-input`、`--yaw-calibration`、`--spatial-14`、`--spatial-dsp`、`--pa-ablation`、`--sample-rate-matrix`、`--integration-15`、`--spatial-wav-export`、`--pipeline-trace`、`--review-153`、`--review-154`、`--combination-gate`、`--spatial-basis`、`--nextgen-models`、`--pa-metric-selftest`、`--apple-music-analysis` 全部原有套件，以及新增的两项：
  - `JacketChecks --spatial-lab-core`（约 1 s，纯 CPU）：11 层顺序与 `inactiveReasons`、103 参数目录唯一性、5 个宏观旋钮边界与映射不变量、旧页面 ID 映射与搜索路由、寻优 122 项基因活跃性断言、静态体检与陷阱修复、评分硬门与单调性、`monoLossDb` 约定、Gram LSR/DSR 正负号自检、NNLS 数学与 P/A 提取闭合/纯度、SRC 实测选型，以及 **6 个内置预设 JSON 的 `imported → validated → exported → imported` 往返一致性、名称唯一性、无本机校准/私有键残留、非 PHASE、开启峰值保护与零 error 级静态冲突**。已 PASS。
  - `JacketChecks --spatial-lab-binaural`（Spatial Mixer 可用时约 33–43 s，不可用时明确 SKIP）：干净直通 vs 自适应参考 vs 外化扩散 vs 重混响的真实离线双耳区分度、PHASE 请求安全回退到 HRTF HQ、纯 CPU 寻优两次独立运行的确定性一致、冻结后留出集验证与预设安全字段。已 PASS。
- 纯 CPU 寻优确定性测试：同一 `seed` 跑两次优化（关闭双耳图以消除渲染器线程非确定性），结构、入围参数与分数完全一致。

### 5.2 视觉与 UI 走查

- 在 Release 二进制新增 `Jacket --settings-fixture <path.png>` 离屏快照能力（将 SwiftUI `NSHostingView` 挂入位于屏幕外的 `NSWindow` 并泵 RunLoop 完成异步排版与曲线绘制，直接 `cacheDisplay` 输出 PNG，无需屏幕录制权限，也不把窗口弹到用户桌面；退出前恢复全部相关 UserDefaults，已用 XML 规范化比对确认零持久化污染）。
- 共渲染并人工检查 30 余张设置快照（深色与浅色、主页、简洁/进阶/专家 Studio、Crossfeed/M/S/自定义 HRIR 锚点、参数搜索与高亮跳转、预设库、体检与寻优表单及结果、方向/标定/链路页、输出/SRC/外部输入/诊断/外观/关于），修复了初版快照中按钮对比度、`ScrollViewReader` 无窗口不滚动、千分位分隔符等视觉细节问题。我本人又独立抽检了主页、简洁 Studio、专家参数跳转、体检结果与统筹寻优结果 5 张快照，确认无文字重叠、无布局错位、评分条与安全门显示正常。

### 5.3 DMG 实测验证

- `zsh Scripts/package.sh --dmg` 退出码 **0**，SDK 链接版本检查 `Jacket SDK: 27.3 (active: 27.3)`，`JacketAnalyzer` 正确链接 `MusicUnderstanding.framework`。
- 打包前全部 **26 项离线门禁套件**依次执行并全部 PASS（含 `--spatial-lab-core`、`--spatial-lab-binaural` 与 6 个内置预设 JSON 门禁），日志中无 `FAIL`。
- `package.sh` 内置 HFS+ FinderInfo 清理、`hdiutil verify` 及**只读挂载后的 strict 签名校验**均输出 PASS。
- 第二次独立挂载 `Jacket-0.17.1.dmg` 复核：根目录含 `Jacket.app`、`Applications` 链接与 `精选预设/`（6 个 JSON + `预设说明.md`）；`Contents/Resources/Presets/` 内含 6 个预设 JSON 与 `README.md`；版本号确认为 **0.17.1 (91)**。
- 挂载中及拷出的 `Jacket.app` 均通过 `codesign --verify --deep --strict`；工作区根目录的 `Jacket-0.17.1.dmg` 通过 `shasum -a 256 -c Jacket-0.17.1.dmg.sha256`（结果 OK）。
- **DMG 二进制实测缩放与风暴隔离自检**：从 DMG 拷出的 `Jacket` 二进制放进独立 Bundle ID 测试包，运行 `JACKET_SETTINGS_RESIZE_SELFTEST`，进程退出码 **0**（`pass = true`）：窗口 `styleMask` 含 `.resizable`、拉大 `1360×900` 与缩小 `940×620` 均精确生效、39 次模拟刷新风暴期间 `SpatialStudioView.body` 重算 **0 次**。
- **正常 GUI 启动实测**：将 DMG 内 `Jacket.app` 拷到 `/tmp/Jacket0171-DMG-Test/` 后用 `open -n` 正常启动（不带任何测试环境变量），5 秒后确认进程存活且路径为该 bundle 的 `Contents/MacOS/Jacket`，随后 `SIGTERM` 干净退出。

### 5.4 0.17.1 热修：设置窗口缩放与滑动流畅度（针对实测反馈）

收到试用 0.17.0（Build 90）后反馈的「设置窗口不能放大缩小」和「滑动变慢」，对正在运行的进程做了只读 `sample` 采样、`top`/`ps -M` 与 `UserDefaults` 核对，定位如下：

1. **主界面曲库代码未被改动**：`ContentView.swift`、`LibraryViews.swift`、`AlbumPageView.swift`、`ArtistPageView.swift`、`PlaybackFacade.swift` 以及 `AudioPlayer.swift` 相对 `origin/main` 的 `git diff` 全部为空。
2. **采样时进程内的现实负载**：
   - 被采样的 Jacket（从 `/Volumes/Jacket 1` 启动的 0.17.0）持久化设置里 `trackingEnabled = true`、`trackerSource = visionCamera`——**摄像头 Vision 头动追踪当时正在运行**：`cameracaptured` 占约 18% CPU，进程内有 12 个 `ANEServicesThread` 与 `VNFaceBBoxAligner` 人脸对齐调用栈，进程物理内存约 1.5 GB（峰值 2.1 GB），系统可用物理内存一度降到约 0.8 GB 并伴随 swap 换页。摄像头头追本身在 0.16.4 就有，开启时确实会消耗摄像头与神经网络算力。
   - 进程 22 分钟累计消耗约 25.9 分钟 CPU 时间（平均超过 1.1 核满载），主线程栈中大量出现 `NSWindow layoutIfNeeded` → `NSHostingView.layout` → `SpatialStudioView` / `SettingsView` / `SpatialStage` / `ParamRowScaffold` / `Picker` 列表布局。
3. **0.17.0 重做设置页时引入的三个设置页自身问题（本次已全部修复）**：
   - **窗口固定尺寸**：SwiftUI `Settings` scene 默认偏好窗口策略未开 `.resizable`，内容列又被限制在最大宽 760 pt。
   - **eager `VStack` 全量实例化**：旧版 `Form` 由 AppKit 懒加载行，而初版重做改成了 `ScrollView { VStack }`；专家层默认展开全部 11 层卡，导致全部 100+ 滑块/输入框/Picker 与房间衰减 Swift Charts 在滚出屏幕后依然全部存活并参与每次布局。
   - **播放/头动状态刷新扩散**：`AudioPlayer` 播放时以 10 Hz 发布 `currentTime`、每 0.5 s 发布一次 `spatialStatusText`（追踪时含实时角度与预测状态字符串），而 `SettingsView`、`SpatialStudioView` 等都通过 `@EnvironmentObject` 订阅了整个 `player` 的 `objectWillChange`——于是每 0.1 秒把整个设置树全量重算重排一次，抢占主线程，既拖慢设置页本身，也拖慢同进程的主界面滑动。

**修复内容**：

- `Settings` scene 声明 `.windowResizability(.contentMinSize)`，并在 `SettingsView` 加入基于 `viewDidMoveToWindow` 的 `NSWindow` 配置器（`SettingsWindowResizeEnforcer`），通过带防递归保护的 KVO 监听 `styleMask`、`contentMinSize`、`contentMaxSize`：一旦 SwiftUI 偏好窗口控制器把 `.resizable` 剥掉或锁死最大尺寸就立即恢复。默认初始内容尺寸约 1120×780、最小 880×540、最大不限制，并去掉空间调校、探针中心、主页、预设页的 760 pt 宽度上限。
- 新增 `SettingsLazyStack`：真实交互使用 `LazyVStack`（只实例化视口附近的层级卡），离屏快照时自动退回 `VStack` 保证完整 PNG。
- 新增 `SettingsPlayerBox`（非观察句柄，按钮动作直接调用 `player` 方法而不订阅 `objectWillChange`）与 `SettingsPlayerReactive`（仅包含行内真正渲染字段的 `Equatable` 快照），给 `SpatialStudioView`、`SoundHomeView`、`SpatialLabCenterView` 与各子表单、`ListeningPresetView` 加 `.equatable()`；高频变化的 `spatialStatusText` 与播放状态块移进极小的局部 `@ObservedObject` 叶子视图；`FilterResponseView`、`SpatialStage`、`SideResponsePreview`、`RoomDecayPreview`、`EarlyReflectionPreview` 加 `.equatable()` 避免播放时无意义重绘图表。
- 新增环境变量自检钩子 `JACKET_SETTINGS_RESIZE_SELFTEST=<输出.json路径>`（仅设置该环境变量时运行，正常启动与使用完全无感；它会通过主窗口 `@Environment(\.openSettings)` 打开真实 `Settings` scene 窗口，测试窗口缩放与刷新风暴隔离）。

**自检实测（独立 Bundle ID 测试包，运行真实 App `Settings` scene 窗口）**：

| 自检指标 | 实测结果 |
| --- | --- |
| `pass` / 进程退出码 | `True` / 0 |
| 窗口 `styleMask` 含 `.resizable`（风暴结束后复查） | `True`（原始 mask `32779`） |
| 最小内容尺寸 `minContentSize` / `minSize` | `[880, 540]` / `[880, 540]` |
| 程序化拉大后实际内容尺寸 | `[1360, 900]`（目标 1360×900） |
| 程序化缩小后实际内容尺寸 | `[940, 620]`（目标 940×620） |
| 模拟 `player.objectWillChange` 风暴次数（25 Hz × 1.6 s） | `39` 次 |
| 风暴期间 `SpatialStudioView.body` 实际重算次数 | **`0` 次**（修复前每次都会重算） |
| 风暴期间全进程 CPU 时间（含主窗口与全部事件处理） | `373` ms |

关于主界面顺滑度：主界面曲库列表代码确实未改动；但 0.17.0 设置页开着时以 10 Hz 重排整个专家层视图树，会与主界面争夺同一个主线程与 WindowServer 渲染资源（采样中 WindowServer 也占约 36% CPU）。0.17.1 消除这种无效重算后，开着设置也不会用无效布局计算拖慢主窗口。若不需要头动追踪，在「空间调校 → 简洁」把「头动追踪」设为「固定正前方」并点「应用更改」（或在「声音主页」点「宽场外部化」一键目标，内置目标不开启追踪）即可关闭摄像头采集，进一步释放 CPU 与内存。


- **GitHub CI 补充说明**：`kimi` 分支代码已正常推送到 GitHub。GitHub Actions `macOS checks` 在推送后两次被触发，但两次都出现 `runner_id = 0`、`steps_count = 0`（在 `macos-26` 队列等待约 15 分钟未分配到任何托管 runner 后被取消，未执行任何代码步骤，非编译或测试失败）。按你的指示不再重试该 CI，改用本机全量门禁与实机测试验证。

---

## 六、复现指南与边界说明

累计相对 `origin/main`（不含文档与预设 JSON）变更代码/配置相关文件 39 个（其中新增代码/测试文件 24 个，含本次热修新增的 `SettingsPlayerBridge.swift`），累计新增约 16,479 行、删除约 2,519 行（含测试与基准引擎）。

### 6.1 常用命令（在仓库根目录执行）

```zsh
# 一键构建、跑全部门禁、打签名 App 与 DMG（DMG 与 Presets.zip 输出在 dist/）
zsh Scripts/package.sh --dmg

# 单独跑新增评测/层级/预设门禁
BIN="$(swift build -c release --show-bin-path)"
"$BIN/JacketChecks" --spatial-lab-core
"$BIN/JacketChecks" --spatial-lab-binaural

# 运行探针评测 / 统筹寻优 JSON 任务（纯离线子进程）
.build/out/Products/Release/JacketAnalyzer probe-lab <job.json> <report.json>
# 快速自检
.build/out/Products/Release/JacketAnalyzer probe-lab-selftest /tmp/spatial-lab-selftest.json
```

本次 6 个预设的完整搜索输入 `job` 与输出报告 `report` 全部保存在 `Docs/Benchmarks/preset-sweeps/`，可直接用 `JacketAnalyzer probe-lab` 重放（同机同 OS build 下数值可复现）。

### 6.2 边界与使用建议

1. **数字域指标 ≠ 主观听感评分**：探针与体检只能看到 Apple Spatial Mixer 的数字输出与合成素材指标，看不到你的耳机频响、耳罩泄漏与个人 HRTF 差异。尤其 `分离`、`外部化` 是相对代理指标。建议先用「体检与对比」筛出前 2–3 名，再在自己耳机上用同一首熟歌、匹配音量做等响试听（仓库自带 `BlindTestKit` 可生成隐藏标签盲听包）。
2. **静态峰值余量带来的响度变化**：内置预设默认开 `peakProtection`（整体线性静态缩放），在较响母带上可能把输出整体降低若干 dB。它不改变动态范围，但响度低的一方在试听中容易显得「不够有冲击力」，AB 时请先调平音量。
3. **实时输入与 PHASE**：外部实时输入有固有能力降级（在线 v1 公式、无 NMF/WPE/LCR/乐器辅助、不做整曲 FIR 升频），自适应用预设（`EXT-1..3`、`FID-1`、`FID-3`）在实时输入上的表现会与本地播放不同（`FID-2` Crossfeed 不受影响）；PHASE 后端不支持 WAV 导出与部分模型/房间功能，内置预设均未采用 PHASE。
4. **安装与权限**：DMG 使用 ad-hoc 临时签名，未经 Apple 公证。首次打开若被 Gatekeeper 提示，在「系统设置 → 隐私与安全性」点「仍要打开」，或把 `Jacket.app` 拖入「应用程序」后右键打开。摄像头头追需要摄像头权限；原生系统头追（`.system`）需 Apple 签名 entitlement（ad-hoc 签名下不可用，会回退固定正前或选摄像头/传感器来源）。
5. **本机已有 Jacket 配置**：DMG 内 `Jacket.app` 使用与原正式版相同的 Bundle ID（`app.jacket.audio`），因此会继承你现有的已应用空间设置、个人预设与偏好，而不会因为升级清空配置。空间设置 schema 完全向后兼容（`ListeningPreset` 仍是 v1）。如想完全隔离试用，可不覆盖 `/Applications/Jacket.app`，直接从 DMG 挂载目录运行或先备份预设。
---

## 0.18.0 全曲库实测精简、真实链路验证与界面结构收口（Build 92，`kimi` 分支）

> 本章为 0.18.0 新增章节。前文 0.17.1 中“6 个内置预设默认开启 `peakProtection`”、“一键目标只改空间参数”等描述对应旧版本状态，**在 0.18.0 中已被本章规则取代**。

### 0. 本轮交付与版本信息

- **版本**：`0.18.0 (92)`（`Resources/Info.plist` 已更新，`.github/workflows/publish.yml` 发布路径与版本校验同步更新到 `0.18.0`，新增 `Docs/Release-0.18.0.md`）。
- **分支**：GitHub `kimi`（提交 SHA 见文末交付清单与 `git rev-parse HEAD`）。
- **内置预设**：由 6 个精简重制为 **4 个**（`EXT-1`、`EXT-2` 外部化；`FID-1`、`FID-2` 保真），存放在 `Resources/Presets/`、App 包内 `Contents/Resources/Presets/` 与 DMG 根目录 `精选预设/` 文件夹。
- **新增/更新的文档与归档数据**：
  - `Docs/Release-0.18.0.md`（本版发布说明）
  - `Docs/Benchmarks/corpus-pruning-summary.json`（匿名精简依据汇总：不含任何用户曲目路径或文件名）
  - `Docs/Benchmarks/preset-final-validation-0.18.0.json`（4 个最终预设的留出集与整曲验证匿名结果）
  - `Resources/Presets/README.md`（预设结构、留出指标、分曲风矩阵与使用前提说明）
  - `README.md`、`Docs/DSP-Hierarchy-and-Studio.md`、`Docs/Spatial-Lab-Evaluation.md`（同步更新路由/参数精简与搜索路由说明）

### 1. 针对你提出问题的逐条回应

#### 1.1 “请你忽略真峰值超过 0 dBTP 的问题（后级 Core Audio 有充足数字衰减）”

已全部落实并写进测试与门禁：
- **硬安全门去真峰**：`SpatialLabContract` 删除了 `truePeakDbTP > 0.2` 硬拦截，`safety` 子分也不再按真峰扣分（现按单声道折叠裕量计算 `100 - max(0, monoLossDb + 3)*3`）。安全门只剩：非有限采样、P/A 互补闭合误差 `> 1e-3`、单声道反相抵消 `monoLossDb < -18 dB`、静态 `.error` 冲突。`truePeakDbTP` 仅作参考展示。
- **SI-SDR 取代原始 SDR 作分离主项**：增加 `primarySiSdrDb`/`ambientSiSdrDb`/`meanSiSdrDb`（含旧 JSON 向后兼容解码），`separation` 使用 `meanSiSdrDb` 并移除了与分离质量无关的 `sendFactor` 奖励。
- **证明 `peakProtection` 的真实物理性质**：全链路对比开/关 `peakProtection`，增益对齐后 SNR = **143.7 dB**（`bestAlpha ≈ 3.91588`，即纯静态压低约 **11.85 dB**，完全不改变音色/频谱/相位）。但它要求整曲准备完才起播（关闭渐进起播），且响度低 11.85 dB 在 A/B 时会被误判为“不够有冲击力”。因此 4 个新预设统一 **`peakProtection = false`、`outputLimiter = false`、`normalization = false`** 按纯线性 DSP 工作，预设门禁断言 `!peakProtection && !outputLimiter`。
- **防止 UI 偷偷把它打开**：
  - 「一键修复常见陷阱」原先在“峰值余量与后级限幅都关”时会强行把 `peakProtection` 改回 `true`，现已移除该行为，探针中心和空间调校页相应过时提示文案一并删除。
  - 预设应用确认框原来每次应用线性预设都弹两条橙色警告，现改为**只在从开启切换到关闭保护时提示一次**（明确说明 Core Audio 后级承担余量），线性预设之间切换不再刷屏警告。
  - **首页“一键目标卡”缺陷修复**：原先只写 `preset.spatial`，不同步 `peakProtection` 与 SRC——用户点击“宽场外部化”后仍然背着全局默认开启的 `peakProtection`（多等整曲扫描并整体压低约 11.85 dB）。现已改为通过 `player.applyListeningPreset` 应用对应内置完整预设（`EXT-1`/`FID-1`/`EXT-2`），保留本机头追偏航校准。

#### 1.2 “提高测试场景的真实性和随机性，多从我的曲库中挑样本，不只测 P/A 分解”

- **全库盘点**：扫描 `~/Desktop/Music` 和 `~/Music` 共 **2,060 个音频文件**，**2,027 首**满足时长（≥55 秒）。
- **严格分层抽样与曲目隔离**：选出 **108 首开发集 + 72 首留出集**，**两组文件路径 100% 不重叠**（不是同一首歌换段落！），覆盖 42 个开发来源目录 / 55 个总来源目录、8 个曲风/声学层（试音曲精选、Live、宽立体声低相干、钢琴/室内乐/古典、管弦/影视游戏 OST、乐队摇滚/数摇/后摇、电子重低音、人声流行/Anisong）。
- **随机场景生成**：每个场景随机抽 1–3 个声源（含单声源与多声源、近距离声源对）、随机方位角、随机主/环境能量比（PAR）、随机房间 RT60 / 预延迟 / 高频阻尼 / 部分相干扩散床。场景类型覆盖多声源混合 `mix`（约 64%）、纯干声 `dryOnly`、纯环境 `ambientOnly` 和真实母带 M/S 宽度缩放 `directMaster`（对照干净 ±30° HRTF）。
- **全链路离线渲染**：每个候选都跑完整 `SpatialPreprocessor` + `SpatialRenderer`（HRTF HQ），同时记录耳谱/ILD/谱形/梳状误差、IACC、侧中比、Mid/Side 波形 SNR、单声道折叠、瞬态 crest、抽吸比、窗接缝跳变、P/A 分离 SI-SDR 与 LSR 泄漏、CPU 核·秒成本、真实曲库整曲 `AudioPipeline.prepare` 复核指标。理想参考用干净 HRIR 与干净环境床 MIMO 核做 FFT 卷积生成，自检与直接渲染一致性 **141.9 dB / 141.8 dB**。
- **数据规模**：开发集 Batch 1 完成 **9,192 条**记录、留出集 Batch 2 完成 **5,599 条**独立场景记录；随后又有数千条针对路由、前角、扩散参数映射与 FID 低发送池的补充开发集记录，以及 12 首完整歌曲的乐器辅助三组对照与 6 首留出歌曲的最终整曲复核。
- **隐私保护**：所有曲目只通过匿名 ID（`DEV-xxx`/`HOLD-xxx`）与通用曲风层名出现在仓库文档和 JSON 里，GitHub 分支不包含任何你的歌曲文件、路径或文件名清单。

#### 1.3 “你的这些测试方式确定能反映设置的能力吗？而不是只反映特定测试/角度/曲风？”——这是本轮最有价值的追问，我们边测边纠了三个真实的评测坑

**坑一：合成/单一固定测试床偏袒特定模型或角度。**
- 例如固定测试床 `baselineSettings` 前角设在 30°、发送偏高、路由固定时，不同分解模型表现会被这一特定前角和路由支配。我们因此改为多场景随机方位/PAR/房间混合场景，并要求**开发集→留出集排序可迁移**（12 对阶段配对审计）。

**坑二：评分把“贴近正前参考”误当“外部化好”，结果奖励了“不做处理”和“环境留在正前”。**
- 评分卡里的 **F 其实是物理保真分（Fidelity，耳谱误差、梳状、ILD、IACC 贴合参考、瞬态）**，**X 才是外部化参考分**（宽度/去相关 + 分离/纯度 + 中央保真）。在评测里曾出现“不分解旁路 `noDecomp` 的 F 最高”的现象——因为它输出最接近原声参考。
- 更严重的是发现了**引擎级自我抵消陷阱 `.bed`（双声道环境床）**：
  - 用独立 L/R 白噪声激励做正延迟 MIMO 互相关 IR 投影到 11 向单位能量 HRTF 基（NNLS 能量权重）测量：`.bed` 把环境残差 `y_sent` 通过普通 2 声道 `.ambienceBed` 节点 `bedPlayer` 播放，**方向能量 100% 在正前 ±30°（侧向 0%、后向 0%，RMS 角 30°）**。
  - 前方点源 `leftPlayer`/`rightPlayer` 播放 `l = x − y_sent`，角度由 `sideAzimuthDeg`（`frontAngle`）决定。当 `sideAzimuthDeg = 30°` 时，`l` 与 `y_sent` 用同一个 ±30° HRTF 传递核进耳朵，`l + y_sent = x` **精确加回原始输入**！全链路 PCM 实测：任意模型（P2/v1 等）、任意发送（0.08/0.22 到 0.6/1.0）下，`.bed` 输出与干净原声直通的 **SNR 高达 140.6 dB（仅 float32 精度差 `2.4e-7`）**。
  - 这解释了第一轮路由测试里 `.bed` 为什么“F 最高、耳谱误差最小”：在基线 `sideAzimuthDeg = 30°` 下，它**根本没让 P/A 改变双耳声音，而是变成了假装在工作的高保真旁路**，同时还白付 P/A 的 CPU 开销！Batch 1 里旧 `EXT-1`（前角 26.54°）和旧 `FID-3`（前角 37.5°）偏离 30° 所以没全抵消，但 `.bed` 的环境依然全部放在正前 ±30° 床，它们的“高保真”也有相当部分来自“环境没离开正前方”加上房间混响润色。
  - 顺带解释了早先测到的 `layout.ambienceBed` 与 `layout.directStereo`（房间关闭）波形差仅 `1.8e-7`（SNR 140.8 dB）的现象：两者当时都相当于把立体声放在 ±30° 听。
- **低灵敏度/失效指标审计**（独立统计子代理完成，脚本纯标准库复核，自检误差为 0）：
  - **跨 12 阶段、15 个指标，所有“开发集 95% CI 显著且留出集 95% CI 显著反向”的配对次数全部为 0**——指标没有“系统性骗我们”。
  - 最稳指标：`earSpecErrDb`（耳谱形状误差）和 `iaccOut`（双耳输出 IACC）跨曲 Spearman 中位数都是 **1.000**（12/12 阶段）；`combRippleDb` 中位 **0.879**；`lsrAP` / `lsrPA` 泄漏指标 **0.98+**；`pSiSdrDb` 中位 0.986（但微调档跨度 <0.3 dB 时区分度下降）。
  - 失效/不适合排序指标：`abs(iaccDelta)` 中位 Spearman **0.269**（多为不显著噪声）；**`irDrrDb`/`irC80Db`/`irLateIacc` 三个 IR 缓存字段在 10/12 阶段恒为 `40/40/0`**，在 room 阶段也只是候选固定常数（不随曲目/场景变化，纯“认候选名字”），已从本轮预设选型中剔除。
  - `frontStructure` 的 F Spearman 0.333 查清原因是 **LCR 25%–100% 五档两两差异 0/10 显著**（近乎完全等价），打平候选随场景曲目交互换名次；两边唯一 100% 复现显著垫底的只有 `front.five.parametric`。

**基于上述纠偏，选型改为直接优化经过跨曲验证的原始物理量并加透明硬约束，不再盲信单一综合加权分。** 开发/留出曲目严格隔离，预设参数冻结后才第一次接触留出集。

### 2. 你问的几个具体设置问题，实测答案汇总

#### 2.1 “你的所有预置方案中都选了 Wiener P2，是不是另两个没优势可以删掉？”

**不能删，另外几个内核各有不可替代的优势——0.18 的 4 个新预设直接用了 4 种不同内核，没有一个共享模型：**

| 内核 | 在本轮真实全链路测试中的优势 | 代价/适用边界 | 0.18 预设采用 |
| --- | --- | --- | --- |
| **稳健 Wiener（`enhanced`）** | 固定宽带发送下耳谱误差与 F 优于 v1/P2；在四声道环绕床组合下拿下更低 IACC（更宽去相关）同时梳状低（0.81）；CPU 开销低于 P2/APES | 不读 `ip`/`shrink`/`transientProtection` 协方差保护参数（有自己的不平衡约束参数 `primaryImbalanceConstraint`） | **EXT-1** |
| **Wiener P2（`pa-param-wiener-v1`）** | 环境→主声串音抑制最强：`lsrAP` 在曲库 `mix` 上明显低于 v1/APES/enhanced/classic（例如 devB 对照约 −7.6~−8.4 dB vs 其他模型约 −5.8~−6.5 dB），主声分离 `pSiSdr` 最高（约 5.5 dB vs 4.9–5.1），主声最干净 | 掩膜改动大，耳谱形状染色相对高（固定测试床上 F 低），且 **P2 的 `ParametricWienerPAModel` 根本不读取 `ip`（`primaryImagePreservation`）**，在 P2 下调 `ip` 滑块只影响后续聚焦/去相关条件 | **EXT-2** |
| **经典 PCA（`classic`）** | 极低发送下梳状与耳谱误差极低，且是所有分解模型中**计算开销最低**的之一 | 只读取「稳定中央声像」`stabilizeCenter`，**不读取 `ip`、`shrink`、起音/低频保护滑块**（之前同参数扫描里 PCA 多档并列的部分原因就是这些参数对它无效） | **FID-1** |
| **协方差 v1（`spatial-stack-v1`）** | 均衡基线、支持实时输入因果公式与「主声置信保护」：置信保护在开发/留出一致提高 F/X 并把干声→环境泄漏降低约 **2.1–2.8 dB** | 开 E7/多分辨率反而明显变差（下面单列） | **FID-2** |
| 方向先验 APES | 干声频谱保真与端到端耳谱误差在部分条件较好 | 环境抽取相对克制；在本轮预设竞争中未进前二 | 保留在常规 5 模型选择器里可手动选 |

隐藏的后验 Wiener v2（`posteriorWiener`）本来就退休隐藏，本轮保持退休不进可选列表（分离 `sSep` 明显差：32.9–34.1 vs 其他 47–57）。

#### 2.2 “精修与乐器辅助到底有没有正面作用，为什么你所有预置方案都不选择？”

- **NMF（空间 EM 精修）**：有一点点“纯度”作用——主要把干声漏入环境减少约 **1 dB**，留出集 X 有时略高零点几分；但它使前级准备耗时增加数倍，且对 F 提升不稳定。因此常规精修只保留「关」与「NMF」，只有参数确实能在低发送精修场景自证时才进预设——本轮 4 个预设测试的 NMF 邻域候选均未打赢无精修版本，故 **4 个预设全部 `refine = off`**。
- **WPE 与 NMF+WPE（combined，含持续音保护）**：在 v1、P2、APES 三个模型上、在开发集和留出集上**同时拉低 F 和 X**（例：留出集 v1 combined F 41.25 / X 47.77 vs off 42.31 / 48.94；APES WPE 42.54 / 47.54 vs off 43.83 / 48.88）。**没有正面端到端收益，已从常规精修选择中精简掉**（旧预设兼容解码，专家层可对照）。
- **乐器辅助（`next.understand`，Music Understanding 人声/鼓/贝斯活动引导）——首次做真实曲线整曲实测**：
  - 先查代码发现机制：`ResidualRouting.route` 在环境残差已经分解出来后，按人声曲线缩放 Mid 发送（人声满活跃时乘 `1 - 0.32*voice`），鼓+贝斯再共同缩放（最多再乘 `1 - 0.12*drum - 0.08*bass`，总上限到 `0.8×`），Side 发送乘 `1 - 0.12*voice` 及鼓贝斯项，45 ms 平滑；少送的部分通过 `l = x − y_sent` 自动留在前级主声总线（互补闭合严格保持）。`understand` 只在 `music` 时间线非空时生效（传空 `MusicGuidance()` 时是完全无操作的假开关）。
  - 又发现整曲审计器 `SpatialFullTrackAudit` 写死了 `PreparationWork(expectsMusic: false)`，会让离线整曲审计里的 `understand` 拿到空曲线静默失效。已修复为开启时调用 `AppleWorker.guidance` 拉真实 Apple Music Understanding 曲线（并磁盘缓存、落盘每条记录的曲线采样点数与状态），**实测 72 条 `on` 记录全部确认拿到非空真实曲线**。
  - 三组严格对照（12 首真实完整歌曲 × 每首 3 个 20 秒窗口，走真实 `AudioPipeline.prepare` + HRTF HQ 双耳）：A = `understand` 关（基线发送），B = `understand` 开，C = `understand` 关但把中/侧发送**静态降到与 B 相同的平均倍数**（pooled 平均增益 Mid `0.8264`（**−1.66 dB**）、Side `0.8622`（**−1.29 dB**））。
  - **结果**：
    - B 相对 A 在扩散路由上有很小但统计显著的频谱改善（原始耳谱误差 0.7023 → 0.6871 dB，即 **−0.0152 dB**，95% CI `[−0.0180, −0.0124]` 改善侧），但点源路由下梳状反而略变差（+0.0062 dB）。
    - **B 相对 C（静态等平均缩减）几乎没有额外收益**：总体 12 首的 `on − static` 在耳谱、谱形、梳状、IACC、抽吸上的差异全部缩小到 **0.000–0.003 dB 量级，95% CI 基本全部跨 0**；个别子集里不跨 0 的差异也只有 0.001–0.008 dB 且方向互不一致（例如点源路由 `static` 的平均耳谱 0.9643 反而略好于 `on` 的 0.9678）。
  - **结论**：乐器辅助确实在动态调节发送，但它的微弱好处**基本等价于“把环境发送平均拧小 1.3–1.7 dB”**，随乐器节奏动态变化本身没有测出稳定、超越静态调整的听觉/保真优势，还多付整曲乐器分析时间。因此 **不进内置预设**，保留在进阶层作为个人口味开关，并把这一结论直接写进参数说明文案。

#### 2.3 “独立中置 L/C/R 表现如何？”

- 修正了分析脚本里字典推导内层变量遮蔽 bug 后的真实数据：在中央声源子集（`minAbsAz ≤ 12°`，n=15 场景）上，`LCR50 − pairNmf`（同开 NMF 等成本双音箱对照）的 ΔF 仅 **v1 +0.452 [−0.015, +0.919]、APES +0.462 [−0.011, +0.936]、P2 +0.394 [−0.036, +0.824]**（95% CI 都跨 0 或贴 0）；Mid 保真只差约 +0.03 dB。
- LCR 25/35/50/75/100 五档彼此之间差 **<0.07 F**，两两显著次数 **0/10**；而独立中置强制开启 NMF，使前级耗时增加到 **4–8 倍**。
- **结论**：有微弱的中央声源正向趋势，但远不足以支撑五个档位和默认开启成本。**LCR 开关与档位收进专家层**（进阶层只保留双音箱和五方向；旧 LCR 预设仍兼容显示），寻优模板不再默认生成 LCR 候选，4 个内置预设全部用普通前方对（`pair`）。

#### 2.4 “房间部分大多选 Apple Reverb，Jacket 其他几个如何？功能一致为什么不淘汰？”

- 房间引擎在 Jacket 里**功能并不等价、信号通路也不同**：`Jacket` 内嵌早晚混响（烘入各声源总线）、`Apple Reverb`（Apple 空间混响组件）、`镜像反射 + Apple Reverb`（镜像早反射路径）、`分频镜像 + Jacket 晚混响`（`calibrated`，分频 EQ 早反射路径 + Jacket 晚混响，可选 8 向 FDN）。
- 实测（`roomEngine` / `roomEngineDS` 开发/留出双复现）：
  - 固定中等低湿发送下各引擎 F 差很小（0.1–1 分左右）；对整体 `iaccOut` 去相关的额外拉动，**Apple Reverb 只比关房间低约 0.015–0.02**，Jacket / calibrated 更小（多数在 0.005 量级），所以“开房间就能大幅拉宽 IACC”的直觉不成立。
  - 在 `directStereo` 基准上 `roomEngineDS` 的 `calibrated` 有 `comb` 略低（0.782 vs off 0.790）的表现，而在自适应 P/A 下多开混响会轻微增加梳状并拉低分离子分。
- **处置**：房间引擎枚举不强行删到只剩一个（各自声音性格与反射结构不同，且「房间声学」是独立信号层），但**新预设全部关掉人工房间（`erEnabled = false`）**，把房间收为用户按需添加的味料；湿声联动预算 `jointRoomBudget` 保留代码和专家层级（详见下表，它是安全阀不是增强器）；`outputLimiter` 预设全关、留给用户手动。

#### 2.5 “侧后点声源（`.points`）有没有可能测得差但听着好？还是已经有致命问题？”

**明确结论：它没有致命硬伤，不是该被删掉的“坏算法”；它测得差的主因是“艺术方向偏离了我们的参考模型”，加上它的整体去相关贡献确实有限。它已保留在常规环境路由中供手动选择，但在本轮自动寻优的外部化预设竞争中输给了 `.quad` 环绕床。**

证据分三层：
1. **机制层——它真的把环境送到侧后了**：`.points112` 的 NNLS 方向权重为前向 42%、侧向 4%、后向 **54%**（`[-115°:0.25, -30°:0.21, +30°:0.21, +115°:0.29]`），RMS 角 **88°**，去相关激励场 IACC(2kHz) = **0.134**；`points135` 后向 53%、IACC 0.167。对比之下 `.bed` 前向 100%、IACC 0.303——`.bed` 根本不去相关送侧后，而 `.points` 的侧后点位和去相关都是真实物理存在的。
2. **致命伤检查——没有梳状相消或抽走主体**：在纯干声 `dryOnly` 场景下，各路由前级 `front` 总线的频谱形状误差仅 **0.08 dB**、梳状 **0.05 dB**，unity 发送下纯干→环境总线只有 **−23.38 dB**（约 0.46% 能量漏入环境）。它不会破坏干声主总线。
3. **为什么 F 和 X 上分数不如正前床/环绕床**：
   - 我们 GT 参考里的环境参考模型偏前向（±30° 附近），而 `.points` 主动把 54% 环境推去 ±115–135° 后向，后向 HRTF 的频谱与 ILD 特征本来就和前向不同 → “与参考方向的偏差”必然变大，耳谱/ILD 误差指标自然惩罚它。**如果你听感上喜欢侧后有明确点位的包裹感，这个“偏离正前参考”恰恰是你想要的听感，测得 F 低不代表听着难听。**
   - 但也要诚实指出它的**真实局限**：它对**整体双耳 IACC（整体宽度去相关）的降低很有限**。本轮路由测试里 `.points` 的 `iaccOut` 为 0.687–0.697，而 `.quad` 为 **0.661–0.671**，`clean30` 原声参考约 0.709–0.711。原因是强相干主声 `l` 摆在前方主导了双耳相关度，抽出的那点环境残差能量占比不高，送到 ±115° 也拉不下多少整体 IACC（单首音乐 2 kHz 窄带 IACC 各路由都 ~0.857 就是内容相干性主导的例子）。同时 `.points` 的梳状（约 1.12 vs `.quad` 0.85）和耳谱误差（约 1.48 vs `.quad` 1.28）明显高于 `.quad`。
   - 所以在自动寻优里，要同时满足“宽（低 IACC）+ 分离度高 + 透明清晰结像（低耳谱/低梳状）”，`.points` 竞争不过 `.quad`；但我们尊重“离散侧后点位感”这种主观口味，**把 `.points` 保留在常规三项路由里，并把两条路由的实测特点都写进下拉标题与参数说明，方便你按口味切**。

### 3. 淘汰与精简全清单（落到代码与门禁，不只是嘴上说说）

| 环节 / 参数 | 精简动作 | 是否保留旧预设解码 | 验证 / 铁证 |
| --- | --- | --- | --- |
| 环境路由可选列表 `AmbientRoute.selectableRoutes` | 精简为 **`[.quad, .points, .diffuse]`**（`.quad` 从兼容态升回常规） | `.bed`、`.multiband` 保留解码，UI 选中时显示“旧预设保留” tag，切走后消失 | `.bed` 在 30° 前角 PCM SNR 140.6 dB 自抵消为纯直通；`.multiband` 被 `.diffuse + parametricScene` 支配（F 低约 3.6、X 持平）；`.quad` 五维优于 `.points` |
| 参数声源映射 `canUseParametricScene` | 收窄为仅 `.diffuse`（四向扩散）生效 | 原布尔键保留，非扩散下 `cfg.parametricScene=false` | 留出集 `diffuse` 开启耳谱 1.620→1.391、Mid 保真 6.64→7.38；`five` 开启耳谱 1.434→1.621、Mid 7.68→7.04 变差 |
| 评测目录冗余候选 | 移除 `front.five.parametric` | — | 上述收窄后与 `front.five` 完全等价冗余 |
| 残差精修 `selectableRefinements` | 精简为 **`[.off, .nmf]`**；L4 并排 NMF/WPE 原始开关改为仅专家层显示 | WPE、combined 保留解码并标“旧预设保留” | 三模型开发/留出同时拉低 F 与 X |
| LCR 独立中置与 LCR 档位 | 进阶收起 LCR 开关与中置分配（保留 `pair`/`five`），专家层全量；寻优不默认生成 LCR 模板 | 完整保留 | 档间差 <0.07 F、0/10 显著，NMF 前级耗时 4–8 倍 |
| E7 `stateSpacePrior`、`multiResolution` | 保持 `.expert` 移出常规视野；预设禁用并写入门禁断言 | 完整保留 | E7 F −3.85、干→环境泄漏 −29.06→−22.35 dB；多分辨率 F −1.5 |
| 协方差去相关（发送级/残余级） | 保持专家层，寻优模板统一清零不生成双重协方差 | 完整保留 | F/X 影响 <0.1 分；双非零 `.error` 不变量门禁保留 |
| 低灵敏度滑块 `primaryTransientProtection` / `primaryBassProtection` | 专家微调，文案写明全行程 F 变化 <0.02 | 完整保留 | 0.3–0.95 / 0.25–0.92 区间 F 差 <0.02 |
| 参数读取范围说明 | `ip`（`primaryImagePreservation`）与 `shrink`（`primaryStatisticalShrinkage`）文案写明各模型是否读取，避免无效滑块制造假差异 | — | 源码核实：P2 `ParametricWienerPAModel` 不接收 `ip`；PCA/稳健 Wiener 不读 `ip`/`shrink` |
| 房间 `jointRoomBudget` 联动预算 | 定性为“湿声功率预算安全阀”，专家层，不进预设 | 完整保留 | 平时 `wetTrimDB=0`、与基准 `maxAbsDiff=0`；只有极高湿 `late=-4 dB` 才 `wetTrimDB=-5.43 dB` 介入 |
| 渲染后端 `Apple Auto` | 从 4 处常规用户后端选择器精简（保留脉冲诊断选择器与旧值显示 tag） | 完整保留（`effectiveBackend` 映射未改） | 离线 HRTF HQ 下与 `HRTF HQ` **`maxAbsDiff = 0.0`，SNR 345.4 dB** |
| 发送三自由度 `blend * midSend * sideSend` | 证明冗余并 canonical 存储 `blend = 1`，两个有效发送滑块独立读写；宏观旋钮同步只调有效发送 | 原字段照常编码 | `blend0.5/mid0.6/side0.8` vs `blend1/mid0.3/side0.4` 全链路 **`maxAbsDiff = 0.0`** |
| 寻优器模板 `SpatialOptimizer.buildTemplates` | 路由只取 `selectableRoutes`，`.diffuse` 配 `parametricScene`，去掉强制协方差、WPE 模板，精修改 NMF / NMF+跨窗连续；五方向模板显式关掉非扩散参数映射 | — | `--spatial-lab-binaural` 纯 CPU 寻优确定性与留出验证门禁实跑通过 |
| 参数目录 | **103 个键一个不删**（保护搜索索引、`inactiveReasons` 完整性与测试契约），通过 `tier` 与 UI 过滤分层 | 完整保留 | 静态唯一性、`min<=max`、基因活跃性自检在 `--spatial-lab-core` 通过 |

### 4. 界面结构按你的最新要求重构（0.18.0 落地）

1. **「空间调校」页直接删除 L0、L1、L2、L10 四张层级卡**：
   - 实现方式：`SpatialStudioView` 新增 `scope`（`.spatialMain` / `.binauralHead`）模式，`spatialMain` 只渲染 **L3–L7**（L3 分解、L4 精修与乐器、L5 环境发送、L6 前方布局、L7 房间）。
   - 底部/顶部同步清理：顶部层级跳转胶囊条、专家层「跳到层级」「全部展开」「仅展开生效层」都只列本页可见层级，不会点了空跳。
   - 简洁层原先合并的「房间 + 渲染后端 + 头位」卡拆清：「空间调校」简洁层只保留方案与摆位、分解与环境发送、以及纯房间卡「房间空间感与混响」，不再重复出现升频、峰值余量、限幅或后端/头位控件。
   - **不破坏底层契约**：`SpatialDspHierarchy.inspect` 仍返回完整 L0–L10 报告（首页 L0–L10 信号链透视、体检、`inactiveReasons` 与测试 11 层顺序断言照常工作）。升频与滤波在侧栏「升频与滤波」（`src`）独立页调整，峰值余量与电平在「输出与电平」（`output`）独立页调整；搜索升频键直达 `src`、电平/限幅键直达 `output`（原有 `isGlobalDSP` 路由已验证保留）。
2. **新增独立侧栏页「双耳与头动」**（`id: binaural`，放在「空间与测量」分组、空间调校下方，图标 `ear`）：
   - 渲染 **L8 双耳渲染** 与 **L9 头动与听者姿态** 完整两层（含 L8 后端与个性化状态、进阶/专家层自定义 HRIR 参数与 `customHRIRExpanded` 联动、L9 `trackingCalibrationExtras` 全部校准功能）。
   - 简洁层配两张专属卡：「双耳渲染」（HRTF HQ 选择器、PHASE 选项、自定义 HRIR 入口按钮直达进阶 L8）与「头动与听者姿态」（固定正前 / 自动头动追踪 / 手动测试分段选择、来源提示、手动偏航角）。
   - **与空间调校共享同一个 `SpatialDraftStore` 和底部草稿栏**：在「双耳与头动」改完参数同样显示底部「应用更改/撤销」，侧栏草稿圆点也在该页显示；页面共享同一个 tier 记忆与锚点高亮。
   - **搜索路由同步改好**：`binauralRender` 和 `headTracking` 的非全局参数搜索命中（以及旧 `.renderer`/`.pose` 面板关键词命中）`pageID` 改为 `binaural`，自动跳到新页对应卡片；新增 `--spatial-lab-core` 断言覆盖 `trackerSource`/`next.backend`/`listeningPose` → `binaural`、`peakProtection` → `output`、`converter` → `src`。
3. **简洁层分解模型选择器从 3 项扩充到 5 项**：补上 `稳健 Wiener（enhanced）` 和 `经典 PCA（classic）` 可直接选择的 tag，并让 `paPlainTitle` / `paProsCons` 给它们正式中文名和客观实测说明（不再写成“仅旧预设保留”）。这样 4 个新内置预设各自用的稳健 Wiener、P2、经典 PCA、v1 模型在简洁层都能正确高亮、一键切换。

### 5. 性能与工程过程中的优化

- **评测器 FFT 建表缓存优化**：剖析卡慢的 `corpus-bench` 采样发现主线程大量时间（单样本中 648/740 采样点）耗在 `SpatialCorpusDSP.linearConvolution` 内部的 `vDSP_create_fftsetupD`（对约 2^21 点长序列每次卷积都重新建 FFT 表并销毁，而实际 FFT 变换只要几十毫秒）。已改为按 `log2n` 的线程安全进程级缓存复用 `FFTSetupD`，**FFT 变换与逐样本复数乘加代码完全不变（数值逐比特一致）**，并通过 `--spatial-corpus-core` 的参考核一致性（141.9 dB）与分片确定性自检复核。这同时大幅加快 App 内「曲库实测」页后续使用体验。
- **并行子代理（swarm）分工与及时纠偏**：
  - 第一批并行派出 4 个子代理：Core 层级/目录/寻优精简、设置与探针 UI 精简、指标跨曲可靠性统计分析、预设寻优验证。前三个高质量交付；预设寻优子代理陷入“反复扩写单个巨型 Python 脚本”的循环（12 分钟未跑一条评测、脚本达 86 KB 且硬编码时间盒失效），及时终止止损。
  - 随后改为**父代理写定精简且经冒烟测试的固定脚本、`AgentSwarm` 派 3 个子代理只执行与核对结果**：第二轮 3 条腿（外部化池、保真池、乐器辅助 12 首整曲三组对照）在约 11.5 分钟内并行全部跑完并返回精确表格。
  - 后续又识别出局部精修脚本候选膨胀导致单分片需跑 375–500 条长场景记录、以及 Apple 离线 HRTF 在部分房间配置下走 `firFilterTimeDomain` 耗时过长的问题，果断放弃冗余候选重算，直接用**已完整落盘的开发集数据按预先声明的透明约束冻结预设**，把剩余算力集中到 72 首独立留出曲目与整曲复核。冻结后的 4 个预设参数在接触留出集前未再改动任何一位小数。

### 6. 最终内置 4 预设与独立留出验证结果

#### 6.1 4 个冻结预设的身份与结构（参数在接触留出集前已完全固定）

| 预设（JSON 文件名） | 模型内核（`primaryAmbientAlgorithm` / `modelVersion`） | 环境路由与空间结构 | 有效发送与开关 | SRC / 电平 |
| --- | --- | --- | --- | --- |
| `EXT-1.json`（EXT-1 · 稳健环绕外部化） | `enhanced` / `spatial-stack-v1` | 四声道环境床 · 前角 ±32° | Mid 0.40 / Side 1.00（blend=1 canonical） · 房间 关 · 精修 关 | Jacket 2× Halfband · 峰值余量关 · 限幅关 |
| `EXT-2.json`（EXT-2 · P2 清透宽场） | `covarianceModel` / `pa-param-wiener-v1` | 四声道环境床 · 前角 ±30° | Mid 0.35 / Side 0.95（blend=1 canonical） · 房间 关 · 精修 关 | Jacket 2× Halfband · 峰值余量关 · 限幅关 |
| `FID-1.json`（FID-1 · 经典 PCA 保真） | `classic` / `spatial-stack-v1` | 四向扩散 · 前角 ±30° · ambientAngle 115° · 扩散 0.45 + E6 参数映射 | Mid 0.12 / Side 0.30（blend=1 canonical） · 房间 关 · 精修 关 | 原生采样率（不升频） · 峰值余量关 · 限幅关 |
| `FID-2.json`（FID-2 · v1 置信保真） | `covarianceModel` / `spatial-stack-v1` | 四向扩散 · 前角 ±30° · ambientAngle 115° · 扩散 0.45 + E6 参数映射 | Mid 0.12 / Side 0.30（blend=1 canonical） · 房间 关 · 精修 关 · 置信保护开 | 原生采样率（不升频） · 峰值余量关 · 限幅关 |

#### 6.2 72 首完全独立留出曲目 × 64 随机场景（新种子 880123）盲测总表

说明：`JExt` 为本轮外部化选型约束分（越不负/越高代表在低耳谱、低梳状、单声道安全约束下 IACC 越去相关、`lsrAP` 分离越好）；`JFid` 为保真约束分（越高代表耳谱、梳状、ILD 误差与串音泄漏越低）。`iaccOut` 为双耳输出相干性（越低越宽/越去相关）。所有候选均在 48 kHz 离线链路渲染。

| 候选 | JExt ↑ | JFid ↑ | IACC ↓ | 耳谱误差 dB ↓ | 梳状纹波 dB ↓ | ILD 误差 dB ↓ | mix `lsrAP` dB ↓ | 安全率 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| EXT-1 · 稳健环绕外部化 | -166.53 | -53.13 | 0.6614 | 1.337 | 0.924 | 1.794 | -6.08 | 100% |
| EXT-2 · P2 清透宽场 | -168.55 | -52.80 | 0.6672 | 1.359 | 0.871 | 1.807 | -7.06 | 100% |
| FID-1 · 经典 PCA 保真 | -177.39 | -49.64 | 0.7026 | 1.200 | 0.885 | 1.757 | -5.98 | 100% |
| FID-2 · v1 置信保真 | -178.65 | -49.56 | 0.7065 | 1.185 | 0.888 | 1.762 | -5.68 | 100% |
| 旧 EXT-1（线性模式重测） | -159.93 | -48.73 | 0.6478 | 1.164 | 0.919 | 1.729 | -7.85 | 100% |
| 旧 FID-3（线性模式重测） | -160.67 | -51.94 | 0.6350 | 1.181 | 1.076 | 1.854 | -7.92 | 100% |
| 干净 ±30° 原声直通对照 | -189.53 | -47.45 | 0.7142 | 1.143 | 0.880 | 1.754 | — | 100% |
| 自适应 v1 常规基线对照 | -196.48 | -61.15 | 0.6873 | 1.544 | 1.202 | 1.871 | -6.44 | 100% |

#### 6.3 逐场景配对差与 95% 置信区间（同场景严格配对，非跨批次比绝对均值）

**外部化预设 vs 干净原声与旧预设**（`ΔIACC` 负 = 比对照更宽/更去相关；`Δ耳谱`/`Δ梳状` 负 = 误差/纹波更低更干净；区间不跨 0 即统计显著）：

| 比较 | ΔIACC [95% CI] | Δ耳谱误差 [95% CI] | Δ梳状 [95% CI] |
| --- | ---: | ---: | ---: |
| EXT-1 · 稳健环绕外部化 − 干净 ±30° 原声直通对照 | -0.0528 [-0.0611, -0.0445] | +0.194 [+0.125, +0.263] | +0.044 [-0.024, +0.113] |
| EXT-1 · 稳健环绕外部化 − 旧 EXT-1（线性模式重测） | +0.0136 [+0.0014, +0.0259] | +0.173 [+0.095, +0.250] | +0.005 [-0.044, +0.054] |
| EXT-1 · 稳健环绕外部化 − 旧 FID-3（线性模式重测） | +0.0265 [+0.0190, +0.0339] | +0.156 [+0.089, +0.223] | -0.152 [-0.204, -0.100] |
| EXT-1 · 稳健环绕外部化 − 自适应 v1 常规基线对照 | -0.0258 [-0.0318, -0.0199] | -0.207 [-0.255, -0.160] | -0.278 [-0.325, -0.232] |
| EXT-2 · P2 清透宽场 − 干净 ±30° 原声直通对照 | -0.0470 [-0.0561, -0.0378] | +0.217 [+0.146, +0.288] | -0.009 [-0.066, +0.047] |
| EXT-2 · P2 清透宽场 − 旧 EXT-1（线性模式重测） | +0.0194 [+0.0065, +0.0323] | +0.195 [+0.115, +0.276] | -0.049 [-0.088, -0.009] |
| EXT-2 · P2 清透宽场 − 旧 FID-3（线性模式重测） | +0.0323 [+0.0236, +0.0409] | +0.178 [+0.104, +0.253] | -0.205 [-0.276, -0.135] |
| EXT-2 · P2 清透宽场 − 自适应 v1 常规基线对照 | -0.0201 [-0.0251, -0.0150] | -0.184 [-0.224, -0.145] | -0.332 [-0.393, -0.271] |

**保真预设 vs 旧预设与干净原声**：

| 比较 | Δ梳状 [95% CI]（负更干净） | Δ耳谱误差 [95% CI]（负更低） | ΔIACC [95% CI]（正=更接近原声相干） |
| --- | ---: | ---: | ---: |
| FID-1 · 经典 PCA 保真 − 旧 FID-3（线性模式重测） | -0.191 [-0.277, -0.105] | +0.019 [-0.059, +0.096] | +0.0676 [+0.0585, +0.0767] |
| FID-1 · 经典 PCA 保真 − 旧 EXT-1（线性模式重测） | -0.034 [-0.057, -0.011] | +0.035 [-0.076, +0.147] | +0.0548 [+0.0429, +0.0666] |
| FID-1 · 经典 PCA 保真 − 干净 ±30° 原声直通对照 | +0.005 [-0.016, +0.027] | +0.057 [+0.039, +0.074] | -0.0116 [-0.0143, -0.0090] |
| FID-2 · v1 置信保真 − 旧 FID-3（线性模式重测） | -0.188 [-0.274, -0.101] | +0.004 [-0.075, +0.083] | +0.0716 [+0.0624, +0.0808] |
| FID-2 · v1 置信保真 − 旧 EXT-1（线性模式重测） | -0.031 [-0.054, -0.008] | +0.021 [-0.093, +0.135] | +0.0587 [+0.0468, +0.0707] |
| FID-2 · v1 置信保真 − 干净 ±30° 原声直通对照 | +0.009 [-0.012, +0.029] | +0.042 [+0.028, +0.056] | -0.0077 [-0.0100, -0.0054] |

#### 6.4 分曲风真实母带矩阵（`directMaster` 96 场景，覆盖全部 8 个曲风层）

- `EXT-1 · 稳健环绕外部化`：8 个曲风层中，梳状低于旧 FID-3 的有 **7/8** 层、低于旧 EXT-1 的有 **7/8** 层；耳谱误差低于旧 FID-3 的有 **7/8** 层；IACC 低于干净 ±30° 原声参考的有 **7/8** 层。
- `EXT-2 · P2 清透宽场`：8 个曲风层中，梳状低于旧 FID-3 的有 **7/8** 层、低于旧 EXT-1 的有 **7/8** 层；耳谱误差低于旧 FID-3 的有 **7/8** 层；IACC 低于干净 ±30° 原声参考的有 **7/8** 层。
- `FID-1 · 经典 PCA 保真`：8 个曲风层中，梳状低于旧 FID-3 的有 **7/8** 层、低于旧 EXT-1 的有 **5/8** 层；耳谱误差低于旧 FID-3 的有 **7/8** 层；IACC 低于干净 ±30° 原声参考的有 **7/8** 层。
- `FID-2 · v1 置信保真`：8 个曲风层中，梳状低于旧 FID-3 的有 **7/8** 层、低于旧 EXT-1 的有 **5/8** 层；耳谱误差低于旧 FID-3 的有 **7/8** 层；IACC 低于干净 ±30° 原声参考的有 **7/8** 层。

| 曲风层 | EXT-1 · 稳健环绕外部化 | EXT-2 · P2 清透宽场 | FID-1 · 经典 PCA 保真 | FID-2 · v1 置信保真 | 旧 EXT-1 | 旧 FID-3 | 干净 ±30° 原声直通 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 乐队摇滚/数摇/后摇（耳谱/梳状） | 1.473 / 0.782 | 1.440 / 0.744 | 1.354 / 0.828 | 1.350 / 0.828 | 1.622 / 0.823 | 1.697 / 0.979 | 1.335 / 0.838 |
| 人声流行/Anisong（耳谱/梳状） | 1.594 / 0.792 | 1.558 / 0.757 | 1.542 / 0.841 | 1.537 / 0.841 | 1.603 / 0.868 | 1.819 / 1.053 | 1.524 / 0.859 |
| 宽立体声/低相干（耳谱/梳状） | 1.496 / 0.836 | 1.490 / 0.808 | 1.408 / 0.928 | 1.404 / 0.928 | 1.542 / 0.931 | 1.649 / 1.052 | 1.385 / 0.950 |
| 电子/重低音/嘻哈（耳谱/梳状） | 1.602 / 0.779 | 1.573 / 0.771 | 1.545 / 0.832 | 1.543 / 0.833 | 1.631 / 0.855 | 1.851 / 1.097 | 1.537 / 0.841 |
| 管弦/影视游戏OST（耳谱/梳状） | 1.550 / 0.851 | 1.514 / 0.829 | 1.454 / 0.906 | 1.449 / 0.912 | 1.640 / 0.886 | 1.805 / 1.129 | 1.441 / 0.930 |
| 试音曲精选（耳谱/梳状） | 1.425 / 0.749 | 1.420 / 0.733 | 1.306 / 0.881 | 1.302 / 0.883 | 1.575 / 0.967 | 1.586 / 0.989 | 1.280 / 0.902 |
| 钢琴/室内乐/古典（耳谱/梳状） | 1.488 / 0.837 | 1.448 / 0.801 | 1.422 / 0.885 | 1.419 / 0.885 | 1.468 / 0.902 | 1.641 / 1.061 | 1.411 / 0.894 |

#### 6.5 6 首留出歌曲完整整曲 `AudioPipeline` 复核（每首 3 个窗口 × HRTF HQ）

复核歌曲曲风（全部来自未参与选型的 72 首留出集）：人声流行/Anisong、乐队摇滚/数摇/后摇、电子/重低音/嘻哈、钢琴/室内乐/古典、管弦/影视游戏OST、试音曲精选。参考为干净 ±30° HRTF。

| 候选 | 耳谱误差 dB ↓ | 谱形误差 dB ↓ | 梳状 dB ↓ | IACC | 抽吸比 dB | 相对输入响度 dB | 单声道最小 dB | 安全率 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| EXT-1 · 稳健环绕外部化 | 0.510 | 0.480 | 0.513 | 0.738 | -0.255 | +2.00 | 1.52 | 100% |
| EXT-2 · P2 清透宽场 | 0.420 | 0.259 | 0.255 | 0.757 | -0.189 | +1.95 | 1.68 | 100% |
| FID-1 · 经典 PCA 保真 | 0.109 | 0.104 | 0.094 | 0.797 | -0.043 | +1.88 | 1.95 | 100% |
| FID-2 · v1 置信保真 | 0.075 | 0.092 | 0.087 | 0.804 | -0.011 | +1.86 | 1.99 | 100% |
| 旧 EXT-1（线性模式重测） | 0.904 | 0.579 | 0.365 | 0.702 | -0.915 | -3.71 | 1.32 | 100% |
| 旧 FID-3（线性模式重测） | 0.806 | 0.963 | 1.076 | 0.705 | -0.586 | -2.36 | 1.38 | 100% |

#### 6.6 对这组结果的诚实解读（两类测试揭示不同侧面，不夸大也不隐瞒）

1. **真实整曲链路下新预设全面大幅更干净**：在 6 首留出歌曲完整 `AudioPipeline.prepare` + HRTF HQ 渲染中，新 FID 两款的耳谱误差仅约 **0.076–0.109 dB**、梳状仅 **0.087–0.094 dB**、抽吸接近 0（旧 FID-3 为耳谱 **0.806 dB**、梳状 **1.076 dB**、抽吸 **−0.586 dB**）；新 EXT-2 的耳谱误差（**0.420 dB**）不到旧 EXT-1（**0.904 dB**）的一半，梳状与抽吸也明显更低。这说明在**真实歌曲整曲播放路径**上，精简后的低发送/环绕床方案比旧预设透明干净得多。
2. **随机合成 GT 参考下新旧各有优势**：在 72 首留出曲目随机拼混的多声源场景（声源角度随机、对照原始声源 HRTF）里，新外部化预设的 IACC（0.661 / 0.667）显著低于干净原声（0.714，更宽去相关），而旧 `EXT-1`（环境在正前 ±30° 床 + Apple 小房间）在该合成参考下的耳谱误差和 IACC 更低（0.648）。这正说明：把环境留在正前参考方向会在“贴近正前参考”指标上占便宜，但不代表真实整曲听起来更干净。
3. **响度与试听提示**：新预设纯线性不做静态压峰，整曲输出相对原输入约 **+1.86 ~ +2.00 dB**；旧预设在该测试路径下相对输入约 **−2.36 ~ −3.71 dB**。A/B 试听主观响度会影响“好听/有冲击力”判断，你的后级 Core Audio 数字衰减可轻松吸收这 2 dB 差异；比对音色时请保持等响。
4. **路线覆盖**：4 个预设覆盖稳健 Wiener、Wiener P2、经典 PCA、协方差 v1 四种分解内核，外部化用四声道环绕床、保真用四向参数扩散，避开所有已精简的负收益或自抵消选项。偏好离散侧后点位感的用户仍可手动选「侧后独立点声源」。

### 7. 验证与边界声明

- **本地离线门禁**：`Scripts/package.sh` 统一执行全部 **25 项 `JacketChecks` 套件**（含 `--spatial-lab-core`、`--spatial-lab-binaural`、`--pa-metric-selftest`、`--spatial-corpus-core` 等），并对内置 `Resources/Presets/*.json` 做严格门禁（恰好 4 个、EXT 2 + FID 2、名称唯一、导入导出往返一致、canonical 无私有键、线性模式、`layout == .adaptive`、路由属于 `selectableRoutes`、无 WPE/combined、无多分辨率/E7、无 `.error` 静态冲突）。
- **UI 离屏快照与缩放自检**：对精简后的空间调校（简洁/进阶/专家）、新增「双耳与头动」（简洁/进阶/专家）、预设页与首页做离屏 PNG 快照检查布局；保留窗口缩放自检 `JACKET_SETTINGS_RESIZE_SELFTEST` 验证（0.17.1 热修的窗口自由缩放、最小尺寸与 LazyVStack/`.equatable()` 流畅度机制未回退）。
- **DMG 与启动验证**：`zsh Scripts/package.sh --dmg` 完成 ad-hoc 签名、`codesign --verify --deep --strict`（构建期与挂载后各验证一次）、`hdiutil verify` 与 HFS FinderInfo 清理验证；并额外把 DMG 内 `.app` 拷到 `/tmp` 独立目录用 `open -n` 启动独立测试实例，确认存活后用 `SIGTERM` 正常关闭（不触碰你正在运行的 Jacket 与 `/Applications/Jacket.app`）。
- **GitHub 推送与 CI**：推送到 `origin/kimi`（HTTPS 已登录凭据）。本仓库 GitHub Actions 外部 runner（`runner_id: 0`）一直排队无法执行，每次推送后立即取消刚触发的排队任务，避免你的邮箱收到失败通知；本地全量离线门禁已全部实跑通过。
- **诚实边界**：
  - 以上所有空间、分离、保真指标都是本机曲库在 **Apple Spatial Mixer HRTF HQ** 下的**数字域代理指标**，没有替代你的耳机、耳罩密封与个人 HRTF 做真人盲听。外部化“探出头外”的主观感受个体差异很大，强烈建议装好后用同一首歌在首页点「宽场外部化」「保真还原」「沉浸包围」一键 A/B。
  - 4 个新预设假定 Jacket 后级 Core Audio 有足够数字衰减；如果换到别的设备链路上输出峰值贴 0 dBFS 出现听感破音，到「输出与电平」手动开启「整曲峰值余量」或把系统/后级数字音量调低几 dB 即可。
  - 偏好离散侧后点位感（`.points`）的用户不会被预设限制：「空间调校」常规环境形态下拉里保留了「侧后独立点声源」，它的后送机制是真实有效的，只是本次“宽 IACC + 低梳状”自动选型规则下不如四声道环绕床综合。

---

# 0.18.1 (93) 深度精简、菜单式重做、评估驱动淘汰与相干中置重做（kimi 分支本地验证版）

> 版本：`0.18.1 (93)` · 分支：`kimi` · 发布方式：**本地构建 DMG 供直接测试，推送 `kimi` 分支；不 push `main`，不创建 GitHub Release**。按用户明确要求，本轮精简**不再考虑与旧版本的配置兼容性**（已删字段在 JSON 中直接忽略，已删枚举字符串通过 `try?` 安全回退到新默认值）。

## 1. 用户本轮反馈问题的直接回应

1. **“不要出现 L3–L7 字样” / 彻底去 L 编号**
   - 「空间调校」「双耳与头动」UI 中所有 `L0–L10` 编号徽章、跳转胶囊、`L3–L7` 字样全部删除；`SoundHomeView` 首页链路图点击行去掉编号列；设置侧栏摘要、搜索面包屑、卡片标题统一用中文功能名。
   - 内部 `SpatialDspStageID` 仍保留 11 个 case 供 `inspect` 诊断报告、探针与静态检查建模使用，但不再以编号形式呈现给用户。
2. **“空间调教那一页改为和截图里那种菜单式”**
   - 截图 2 的「探针与评测」顶部横向 `.pickerStyle(.segmented)` 菜单栏（同样式、同 padding：`horizontal 20 / top 12 / bottom 10` + `Divider()`）已原样搬到两个 Studio 页面：
     - 「空间调校」（`spatialMain`）：**分解与保护**、**环境发送**、**前方布局**、**房间声学** 四个菜单，一次只显示当前功能面板，不再是一长串折叠卡。
     - 「双耳与头动」（`binauralHead`）：**双耳渲染**、**头动追踪** 两个菜单。
   - 菜单下工具行保留「启用空间音频」开关 + 实时信号链文字 + 右侧「简洁 / 进阶 / 专家」分段切换。菜单选择持久化在 `@AppStorage("jacket.spatial.studioMenu")` / `jacket.binaural.studioMenu`；跨页搜索/锚点跳转 `applyAnchor` 会自动切到目标菜单、层级并滚动高亮。
   - 「分解与保护」进阶/专家卡的分解模块顶部保留完整 5 内核选择（协方差 v1 / Wiener P2 / 方向先验 APES / 稳健 Wiener / 经典 PCA）与「未生效」原因标注；原 L0 移除后失联的渐进起播、起播策略摘要、主声/环境独听收进「分解与保护」面板的「起播策略与分解独听」卡。
3. **“头动追踪的灵敏度设置为什么没有了？”**
   - 原因：灵敏度 `sensitivity` 原先被放在进阶层参数项里，且当姿态来源是 Apple「系统托管头追」（`trackerSource == .system`）时，`inspect` 会把它标为「不生效」（Apple 原生管线自管平滑、限位与预测，不读 Jacket 的偏航增益），简洁层完全没有它。
   - 修复：在「双耳与头动 → 头动追踪」**简洁卡直接展示**姿态来源下拉（`trackerSource`）与「头动追踪灵敏度（偏航增益）」滑块（0.2–3.0×，1.0× 原样跟随、>1 放大偏航、<1 缩小偏航），并在滑块下方常驻写明生效条件（摄像头 / 耳机传感器来源的自动追踪开启且非手动偏航时生效，系统托管由 Apple 原生处理）。目录项 `sensitivity` 标题统一为「头动追踪灵敏度」，`tier = .advanced`。
4. **窗口无法放大缩小 / 主界面流畅度**
   - 保留前一轮的 `SettingsWindowResizeEnforcer` 自由缩放修复与 `SpatialStudioView` 的 `.equatable()` / LazyVStack 轻量 body 防风暴机制。
   - 本轮在独立 Bundle ID 的 `/tmp` 测试副本上实跑 `JACKET_SETTINGS_RESIZE_SELFTEST`：`pass = true`、`windowResizableStyleMask = true`、放大到 1360×900 与缩小到 940×620 实测 contentSize 精确命中、`minSize = 880×540`、`maxSize` 无上限；模拟 25 Hz 播放/电平通知风暴（1.6 秒）期间 `SpatialStudioView.body` 执行次数为 **0 次**。
5. **升频滤波与输出电平管理独立成页**
   - 升频与滤波（`src`）、输出与电平（`output`）继续作为独立侧栏页。后级限幅实体开关 `outputLimiter` 放进「输出与电平」`levelsCard`（锚点 `param:outputLimiter`），搜索「双耳后级限幅」直达该页该锚点，不再跳已删的空间输出卡片。

## 2. “作用不大、应当删掉的”精简总账（不问旧兼容，连死代码一起删）

### 2.1 拆解模型、精修与假滑块
- **Music Understanding（乐器理解/引导）整条链删除**：`MusicGuidance.swift`、`MusicPriorPersistence.swift`、`Sources/JacketAnalyzer/Analysis.swift`（0 字节空壳亦已 `rm` 清理）、`AppleWorker.guidance` 等全删；`otool -L` 验证 `Jacket` 与 `JacketAnalyzer` **均不链接 `MusicUnderstanding.framework`**。曲库/流媒体登录用的 MusicKit 与参数寻优预测 `SpatialParameterPredictor` 保留（与乐器理解无关）。纯 DSP 残差路由在 `Sources/JacketCore/ResidualRouting.swift`。
- **NMF / WPE 残差精修与 E3 跨窗连续性全删**：`Refine.cpp`、`Refine.inc`、`JacketResearch` 的 `jacketRefine*` 与 `jacketAllocateCenter` 导出、`RefinementMode`、`refine`/`refinement`/`nmfEnabled`/`wpeEnabled`/`protectSustains`、`refineContinuity`/`crossWindowPriorBlend` 全删；旧精修实验预设 `Jacket-F-Focus.json`、`Experiments/013a`/`013b`/`013d` 预设目录（剩 22 个实验 JSON，`--combination-gate` 断言改为 `>= 20`）、`Tests/RefinementLab` 以及失效的 `--diffusion`/`--refinement`/`--separation`/`--apple-music-analysis` 门禁与 `publish.yml` 对应套件参数同步删除（`Presets.zip` 也只打包 4 个内置精选预设 + `预设说明.md`，不再混入 M/N/015 实验 JSON）。
- **E7 / E4 / 多分辨率 / 分频扩散删除**：`stateSpacePrior` 与 `SpatialStateSpaceModel.swift`、E4 `posteriorWiener` 与 `PosteriorPrimaryAmbientProcessor.swift`（共享的 `localMixture` 内化到 `PriorGuidedAPESProcessor`）、`multiResolution`/`MultiResolutionAnalysis`、`AdaptiveDiffusion.swift` 与 `.multiband` 路由全删。`SpatialModelVersion` 只剩 `legacy`（v1）、`paramWiener`（P2）、`priorAPES`（APES）三个，`known == selectable`。
- **四个不生效或低灵敏假滑块固定内部常量**：`stabilizeCenter`（固定 `true`）、起音保护（固定 `0.65`）、低频保护（固定 `0.6`）、方向聚焦的用户存储字段与目录键全删（`SpatialPrepConfig` 给分解器传固定常量），不再让用户以为能大幅调保真。
- **保留真正有效参数并突出**：`primaryStatisticalShrinkage` 改名「统计置信收缩」放到进阶层；环境发送以有效 `effectiveMidSend` / `effectiveSideSend` 为主（底层 blend 字段保留在专家存储键中以免无谓改动 160 处引用，UI 简洁/进阶层只给有效发送）。
- **保留 `cameraYawOverride` / `motionYawOverride`（`yawOverride`）**：读代码核实它们并非调试死开关，而是活着的**本机偏航方向校准**（校准 UI 与 `HeadYawCalibration` 实际读取，用于统一摄像头/传感器正负方向约定），因此保留字段、校准入口与编解码。

### 2.2 房间附加开关与死参数级联删除
- 删除 4 个附加开关：`jointRoomBudget`（早晚联动预算，`wetTrimDB` 删除）、`lateSendBudgetEnabled`（中低频晚混响避让，`LateSendBudget.swift` 与 portable 测试删除）、`extraReflections`（二阶反射）、`staggeredReflections`（微时差错位）。分频镜像固定 6 条一阶镜像路径、左右严格对称。
- **保留并推荐 `next.fdnEnabled`（八向 FDN 晚混响）**，目录层级从专家提升为**进阶**。
- 连 `earlyDelayMs`（首组反射延迟）与房间 `transientProtection`（湿声瞬态抑制）也一并删除：它们只被已淘汰的 Jacket 内嵌房间读取。`earlyLevelDb` 保留（分频镜像 `DirectionalRoom.earlySend` 真实读取它，Apple 下界面直接隐藏该滑块）。
- 级联清理：`SpatialRoomProcessor` 的 `FrontRoom`、`State.process` 湿声混合与静态 `process` 入口删除；`State` 简化为纯晚场延迟网络（`lateSample`），`LateField` 继续驱动分频镜像独立晚场；`StreamingSpatialProcessor`、`WindowedPreparation`、`LiveInputDSP` 中对应的 Jacket 前级房间路径全部移除。`LiveInputDiagnostics` 改为验证分频镜像晚场与 FDN 在跨包边界的状态连续性（`--live-input` PASS）。

### 2.3 参数目录与代码一致性
- `SpatialDspHierarchy.parameterCatalog` 最终 **80 键（80 unique）**，与 `SpatialSettingsView.parameterControl` **80 个 case（80 unique）严格 1:1**（Python 静态断言双向差集为空）；`inspect` 所有 `inactiveReasons` 字面键、`desc("...")` 查找键均在目录内（`--spatial-lab-core` 亦逐项断言）。
- `next.backend` 从目录移除（只剩 HRTF HQ 一个后端），双耳简洁卡改为静态信息行「HRTF HQ · Apple 高保真双耳」；进阶层不再显示假后端切换器。

## 3. 房间 4 引擎真实性能评估与淘汰（淘汰 2，保留 2）

### 3.1 评估方法与边界（如实交代）
- 对 4 个房间引擎在 `B1`（自适应参考外化底座）与 `B2`（扩散底座）上做单因子/组合渲染评估：留出候选因当时机器 load average 60–110 争用收敛为 8 个（2 个干房 + 6 个房间组，覆盖全部 4 引擎），每候选跑满 **64 个随机场景纯净配对**（仅同基线内逐场景配对，95% bootstrap CI）；整曲 **7 首跨曲风留出 × 3 窗 = 21 对**；另做 Apple 工厂混响 **12 场景单旋钮消融**。
- 局限：`现场/Live` 曲风层 dev 仅 2 首、hold 0 首，不能对该层下强结论；所有指标为数字域代理（IACC、耳谱误差、梳状残余、Side/Mid、CPU 时间），不等同真人盲听。

### 3.2 关键配对数字（同基线纯净配对）

| 房间引擎 | 宽度（ΔIACC，负为更去相关） | 耳谱 / 梳状代价 | 速度 / 旋钮有效性 | 结论 |
| --- | --- | --- | --- | --- |
| **Jacket 内嵌 ER+LR** | B1 hold ΔIACC **−0.0029**（宽度只有 Apple 的约 1/9） | 与干净分频镜像早反射重叠 | RT60 / delay / damping 单因子对 IACC 影响全在 ±0.0017 内且 95% CI 跨 0（旋钮摆设）；唯一优点是烘入预处理便宜 | **淘汰** |
| **镜像反射 + Apple Reverb (`rays`)** | 比纯 Apple 持续略窄：`rays − apple` IACC hold **+0.0034 [+0.0011, +0.0058]**、整曲 **+0.0042 [+0.0022, +0.0061]** | 与纯 Apple 耳谱染色几乎相同（B1 整曲 Δ耳谱 +0.1626 vs +0.1620 dB）；仅整曲梳状略低一点（−0.0065 dB） | 渲染 CPU 比纯 Apple 贵约 **50%**（0.31 vs 0.19–0.21 s/窗） | **淘汰** |
| **Apple Reverb**（保留，默认引擎） | B1 dev **−0.0295**、hold **−0.0263**、整曲 **−0.0388**；B2 hold −0.0128（在 B2 扩散底座上减半） | 代价是整曲耳谱染色（B1 整曲 **+0.162 dB**）与少量梳状上升（hold Δ梳状 +0.0175，CI 显著） | 准备开销几乎不增，图渲染 CPU 在有效房间里最低 | **保留** |
| **分频镜像 + Jacket 晚混响 · 八向 FDN 子档**（保留并重点推荐） | B2 hold ΔIACC **−0.0156 [−0.0191, −0.0122]**（优于 Apple 在 B2 的 −0.0128）；跨曲风 ΔIACC 方向最一致 | B2 hold Δ耳谱 **−0.0308 [−0.0447, −0.0169]**（更透明）、Δ梳状 **+0.0025 [−0.0141, +0.0191]**（CI 跨 0）。头对头 `calFDN − apple`：整曲 ΔIACC −0.0045（更宽）、整曲 Δ耳谱 −0.0270（更好）、hold Δ梳状 −0.0147（更轻） | 准备 CPU 最高：整曲每首准备多约 1.87 s（5.08 vs 3.21 s） | **保留，`fdnEnabled` 进阶可见重点推荐** |
| 分频镜像 · 无 FDN 子档 | 宽度只有 ΔIACC −0.004~−0.005 | 轻微润色级别 | CPU 比原 Jacket 房间贵约 4 倍 | 保留引擎内非默认子档，不作主推 |

- **Apple Reverb 旋钮消融（12 场景配对）**：纯 Apple 下改 `lateRt60Seconds`、`earlyLevelDb`、`earlyDelayMs`、`lateDampingHz` 对 ΔIACC/耳谱/梳状/IR DRR **精确为 0.00000（95% CI [0,0]）**；真正强效的旋钮是 `sideReverbBlend`（0.25→0.45 → ΔIACC **−0.0220 [−0.0279, −0.0161]**）与 `next.lateEnabled` 开关（关掉后去相关消失，Δ +0.0236）；`erPreset`（映射工厂预设）与 `lateLevelDb`（`reverb.level`）虽被源码读取但单因子影响弱（ΔIACC +0.0013 / +0.0009）。
- **UI 落地**：`RoomEngine` 只剩 `apple`（`"Apple Reverb"`，默认）与 `calibrated`（`"分频镜像 + Jacket 晚混响"`）两个 case；M/S 布局下选分频镜像会安全回退 `.apple`（存储偏好保留并提示）。Apple 引擎下 UI **直接隐藏** RT60、阻尼、早反射电平、八向 FDN 四个不读参数，只留 6 个真正生效控件（房间开关、引擎、工厂预设、发送量、Apple 混响电平、Apple 混响开关）加一段说明。Apple 房间不再伪造早反射 tap 图或显示“无法生成衰减曲线”，而是如实说明工厂 IR 由系统预设决定。
- **内置预设房间策略**：EXT-1 / EXT-2 开启轻 Apple 房间（`Apple Reverb` / `smallRoom` / `sideReverbBlend = 0.12` / `lateLevelDb = -24 dB` / `lateEnabled = true`）——此前在 72 首留出 × 64 场景（种子 650101）实测梳状增量 95% CI 跨 0 且 IACC 显著更低；描述中彻底删除“RT60 0.8 s”。FID-1 / FID-2 保持干房（`erEnabled = false`、`adaptiveRoom = false`）。分频 FDN 房间留给用户在「房间声学」进阶/专家中一键选择（追求更宽且更透明的晚场、不介意多约 1.9 s 准备时间时）。

## 4. 声场布局对比评估与取舍

保留 **4 个布局**：`adaptive`（自适应空间增强 P/A）、`directStereo`（虚拟双音箱）、`msThree`（M/S 三路）、`crossfeed`（独立 Crossfeed），`selectableModes` 同四项（`--spatial-dsp` 断言 `count == 4` 且 `== allCases.count`）。

- **M/S 三路（保留，明确标为“强宽度”选项）**：dev `sg=1, az=30` ΔIACC vs P/A A **−0.1543 [−0.1754, −0.1332]**，hold −0.1517 / vs FID −0.1938；7/7 曲风 95% CI 全 < 0；整曲 IACC 0.556（虚拟双音箱 direct30 为 0.8065）。代价：更宽主要靠侧向能量增强——Side/Mid +4.0~+7.2 dB、耳谱 +0.46/+0.96 dB、梳状 +0.11~0.15 dB、单声道折叠损失 −1.28/−2.90 dB、响度低 1~2.7 dB。`detail` 文案已写明代价。
- **独立 Crossfeed（保留为串音柔化选项，非外化替代）**：`outputDomain = speakerFeed`（电信号域不经 HRTF），CPU 约 0.008 s/场景 vs P/A 0.65 s（约 80 倍快）；−12 dB 档 hold 同域相对原始立体声 ΔIACC +0.0589（左右相关性向中间靠拢、柔化硬偏声像）；与 P/A 定位正交、纯线性低算力。文案注明 −12 dB 左右较自然、强串音（−3 dB）梳状上升约 0.95 且中心补偿使响度低约 1.36–2.18 dB。
- **立体声环境床独立布局 `ambienceBed`（删除）**：干房 yaw=0 时与 `direct30` 双音箱直通逐场景差 **0.00000**（含音乐双耳 SI-SDR 差也为 0）；相对 P/A 环境路由更窄（hold ΔIACC +0.0514 [0.0437, 0.0591]）。唯一理论卖点是转头时世界坐标固定，没有 P/A 替代不了的实测优势。
  - **实现注意（内部测量通道与布局解耦）**：离线参考核 `bedFromL/bedFromR`、参考耳谱与校准去相关行原本借用 `.ambienceBed` 布局名走 `bedPlayer` 的 `AVAudio3DSourceMode.ambienceBed`（Apple 立体声环境床 HRTF 源模式）。本轮把用户布局枚举与这个测量通道彻底分开：`SpatialRenderer.connect(..., stereoBed: Bool = false)` 提供显式测量连接，`SpatialCalibration.render(..., stereoBed: Bool = false)` 与 `SpatialBinauralLab.renderGraph(..., stereoBed: true)` 传入，保留全部参考测量语义。同时修好了 `SpatialCalibration.render` 在 `.quad` 路由未给 `routed` 时误把 2ch 缓冲喂给 4ch `bedPlayer` 的崩溃（改为构造真实 4ch quad `routed` 缓冲，并在 `SpatialRenderer.schedule` 加通道数一致性保护，杜绝 NSException）。
- **五方向前方（已删）**：`FrontPanner.swift` 删除；`SpatialCalibration.three3` 映射到 LCR 3 总线；`SpatialRenderer` 无五总线；`SpatialProbeView` 永远为 nil 的五方向对比卡已删。

## 5. PHASE 渲染后端彻底删除（证据链）

按用户规则“相比 HRTF HQ 没有好处就删掉”，实测确认无收益且代价/缺陷多：

1. **离线评测里的 PHASE 分数全是假分数**：公开 SDK 无离线 PCM 拉取接口；Jacket 的 `SpatialBinauralLab`、`SpatialCorpusBenchmark`、`SpatialFullTrackAudit` 都把 PHASE 强制改回 `.hrtfHQ` 渲染。实测同设置仅切 `next.backend` 为 `"PHASE"` 或 `"HRTF HQ"` 跑 `corpus-bench`，IACC / 耳谱 / 梳状 / SI-SDR / 真峰值 **max abs diff 全为 0.0**，且 JSON 没有回退 `notes` 说明。
2. **实时路径硬限制**：锁系统默认输出设备与采样率（本机当前默认输出是内置扬声器，评测全程未外放、未切默认设备、未触碰用户音频会话），独立时钟靠 `systemUptime` 估算进度；强制 v1 分解与 `.points` 环境，禁用独立中置/流式起播/WAV 导出/自定义 HRIR/标定/后级限幅/实时输入。
3. **房间实现缺陷**：`PhaseTransport.swift` 中 `sendLevel = sideReverbBlend * pow(10, levelDb/20)` 双重衰减（EXT 参数下早场约 −38.4 dB、晚场约 −42.4 dB，`sideReverbBlend = 0` 时为 0），只给前两路加 ER/LR flag，`apply` 不同步房间参数。
4. **删除范围**：`SpatialBackend.phase`、`PhaseTransport.swift`、`PhaseTransport` 引用、`usesPhase`/`canUsePhase`、`phaseSourceTranslation`、Analyzer 中 `import PHASE` 的管线探测块、`phase-overrides` linter、所有 `usePhaseOutput`/`usesSystemPhaseOutput` 播放分支与用户可见 PHASE 提示全部移除；`SpatialBackend` 只剩 `.hrtfHQ`。`otool -L` 确认二进制不再链接 PHASE 框架。

## 6. 纯 DSP 相干中置 LCR：重做过程、曲库实测与诚实定位

### 6.1 重做过程（含踩坑如实记录）
- 第一轮接手时以为 C++ `jacketAllocateCenter` 是中置分配器，后来读代码与实测发现它只是 NMF candidate 路由器的空壳包装；同时流式路径 `Window.center` 在 overlap 混合中读写累加导致崩溃与重复叠加。按用户“用纯 DSP 相干中置重做 LCR”的要求，彻底改为 Swift 实现：
  - `ResidualRouting.swift` 新增 `CenterState`（跨 span 连续的 40 ms 主声能量 `em` 与侧向/环境能量 `es` 包络）与 `ResidualRouting.allocate`：`coh = em/(em+es)`、`d = m * amount * coh²`，写 `center = d`、`l' = l - d`、`r' = r - d`，严格满足 `l' + center = l` 折叠闭合（浮点误差 < 2e-6）。
  - 接入 `SpatialPreprocessor`（含非流式与分块 `commit` 以及 tail flush）与 `WindowedPreparation`（流式）；流式 overlap 的中置总线由 `allocate` 直接覆写而非累加，删掉 `Window.center` 重叠读写。
  - 生效条件 `usesIndependentCenter`：`enabled && layout == .adaptive && adaptiveAmbientBlend > 0 && primaryAmbientAlgorithm == .covarianceModel && next.independentCenter && next.centerAllocation > 0`（稳健 Wiener / 经典 PCA / 非自适应布局下明确标未生效原因）。
  - `--lcr`（`CenterChecks`）验证：双总线 vs 三总线 `L'+C == L` 与 `R'+C == R` 折叠闭合（< 2e-6）、纯反相侧声道几乎不进中置（< 1e-3）、环境床总线不受中置分配影响、fallback 门控、流式中置前缀不可变与收尾帧数精确。

### 6.2 曲库评测方法（新种子、留出冻结、strict 生效验证）
- 脚本与隔离工作目录在 `/tmp/lcr-eval/`（独立 APFS clone 缓存，不污染仓库与旧缓存）；解析真实解码键 `next.lcrEnabled` / `next.lcrAmount`（Swift 属性名是 `independentCenter`/`centerAllocation`，直接写属性名 JSON 会被静默忽略——子代理通过读 `CodingKeys` 抓到并避免了假评测）。
- 底座：`FID-2` 的协方差 v1（`spatial-stack-v1`）+ `.diffuse` 四向扩散底座，`adaptiveAmbientBlend = 1.0`，HRTF HQ，房间/峰值保护/限幅/头追全关。3 个发送底座：`def`（Mid 0.12 / Side 0.30）、`low`（0.20 / 0.45）、`high`（0.40 / 0.95）× 4 档（pair / 0.35 / 0.50 / 0.75）= **12 个候选**。
- 四阶段全部一次通过（退出码 0/0/0/0）：
  - strict smoke（8 首 dev 池 × 16 场景，种子 880000）：LCR 全部 `lcr=true`，与 pair 逐场景差 16/16 非零；
  - dev（108 首 dev 池，48 场景，种子 880001）；
  - **hold（72 首留出池，64 场景，种子 880101，用 dev 冻结参数 `frozen.json`，绝不按 hold 调参）**：跨底座 n=192 配对/档，`safetyPassed` 全部 1.000；
  - fulltrack（6 首跨曲风 holdout 整曲，每首 3 个 24 s 窗，n=18/底座，跨底座 n=54 配对，保护/限幅关）。

### 6.3 关键结果（LCR − 同底座 pair）

留出场景集（hold，跨底座 n=192）：

| 档位 | ΔIACC [95% CI] | Δ耳谱误差 dB | Δ梳状 dB | ΔSide/Mid dB | Δ侧声 SNR dB | Δ双耳 SI-SDR dB | Δ中置 SNR dB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0.35 | −0.0334 [−0.0361, −0.0309] | −0.0975 | −0.0762 | +0.84 | −0.31 [−0.39, −0.22] | −0.33 [−0.47, −0.19] | −0.17 [−0.44, +0.11]（跨 0） |
| 0.50 | −0.0491 [−0.0529, −0.0454] | −0.1241 | −0.0897 | +1.22 | −0.50 [−0.61, −0.38] | −0.53 [−0.74, −0.33] | −0.21 [−0.61, +0.20]（跨 0） |
| 0.75 | −0.0781 [−0.0838, −0.0726] | −0.1386 | −0.0809 | +1.89 | −0.88 [−1.03, −0.73] | −0.97 [−1.28, −0.69] | −0.48 [−1.01, +0.08]（跨 0） |

- 一致性：hold **7/7 个曲风层** ΔIACC 组均全部为负（带具体曲风标签的 20/20 场景跨底座均值全为负；63/64 场景跨底座均值 < 0，192 对中 189 对为负，仅 3 对正向样本出现在 `多声源混合` 组）。

真实歌曲整曲复核（fulltrack，跨底座 n=54 配对均值）：

| 档位 | ΔIACC | Δ耳谱误差 dB | Δ梳状 dB | ΔSide/Mid dB | Δpumping dB | 平均真峰值（仅记录） |
| --- | --- | --- | --- | --- | --- | --- |
| 0.35 | −0.0435 | **+0.264** | **+0.258** | +1.14 | −0.46 | 约 +2.7 dBTP（pair 约 +3.8） |
| 0.50 | −0.0667 | **+0.436** | **+0.382** | +1.67 | −0.68 | 约 +2.3 dBTP |
| 0.75 | −0.1124 | **+0.774** | **+0.583** | +2.62 | −1.09 | 约 +1.7 dBTP |

- **关键反差（回应“指标差但听着好，还是本身致命”的判断框架）**：合成随机声源场景里 LCR 的耳谱/梳状有 −0.08~−0.12 dB 表观改善，但**真实歌曲整曲上这些改善消失且反转为染色变差（耳谱 +0.26~+0.77 dB、梳状 +0.26~+0.58 dB）**。与此同时它的 IACC 去相关是真实且跨曲风稳定的。所以它**不是致命坏掉的空壳**（确实做出正前方中置并降低 IACC），但也**绝不是保真增强**——它是拿原曲中侧平衡与整曲频谱匹配去换“正前中置更集中 + 更宽”的成像取舍。

### 6.4 产品落点（按实测拍板）
- 保留在**进阶 / 专家**「前方布局」页，**开关默认关闭**（`lcrEnabled = false`，4 个内置预设均保持 pair）。文案明确写“空间成像取舍而非保真增强”，不宣传“消除抽吸”或“零染色”。
- 手动开启时的初始 `centerAllocation` 从 0.5 改为 **0.35**（`AppleSpatialOptions` getter、`chooseFront(.center)` 零值恢复与 UI 恢复动作三处一致）：0.35 拿到 0.75 档约 **43%** 的 IACC 降幅，却只占约 **35%** 的 SI-SDR 与侧声 SNR 损失、**44%** 的 Side/Mid 偏移和 **34%** 的整曲耳谱误差增幅。0.50 可作为居中折中手动上调，不建议默认 0.75。

## 7. 评估机制本身的纠错与加固（本轮顺带发现的坑）

1. **离线评测假分数**：PHASE 离线分数曾与 HRTF HQ 完全相同却无回退标注——已把 PHASE 删除；现所有离线评测固定 HRTF HQ（Apple Auto 已证实与 HRTF HQ 逐样本相同并早已合并）。
2. **LCR JSON 键静默不生效**：直接往 JSON 写 Swift 计算属性名 `independentCenter` 会被 Codable 忽略退回 false；评测脚本与报告统一用真实存储键 `lcrEnabled` / `lcrAmount` 并以 `CAND_CFG` 日志 + 非零配对差双重验证生效，禁止“配置写了就算测过”。
3. **`SpatialPrepConfig.modelVersion` 漏赋值自引入 bug**：本轮重写 `init(settings:)` 时一度漏写 `modelVersion`，导致离线 `config.modelVersion` 恒为 `legacy`——被 `--combination-gate` 的 APES 生效断言当场抓住，已修复为 `model = model ? settings.effectiveModelVersion : legacy` 并重跑全部门禁通过。
4. **旧预设引用已删路由字符串**：`M0.json` 的 `"分频扩散"`（`.multiband`）解码安全回退为 `.quad`（符合新无兼容策略），相应快捷控制测试改为显式构造 `.diffuse` + `parametricScene` 全活跃测试台，不再依赖已删枚举。
5. **门控定位原则**：真峰值按用户要求**不作安全门**（用户在 Jacket 之后 Core Audio 有充足数字衰减），只记录展示；反相单声道折叠、非有限采样、配置冲突错误、旋钮假生效（活跃基因却有 `inactiveReason`）继续作为硬门禁。

## 8. 验证与门禁记录

- **全目标 Release 编译**：`JacketCore`、`Jacket`、`JacketAnalyzer`、`JacketChecks` 全量 `swift build -c release` 通过（`BUILD_EXIT=0`）。
- **离线套件**：
  - `Scripts/package.sh` 的 **24 个打包门禁套件**（`--dsp-only`、`--apple-src`、`--release-101`、`--library-clock`、`--lrcself`、`--webdsp`、`--live-input`、`--yaw-calibration`、`--spatial-14`、`--spatial-dsp`、`--pa-ablation`、`--sample-rate-matrix`、`--integration-15`、`--spatial-wav-export`、`--pipeline-trace`、`--review-153`、`--review-154`、`--combination-gate`、`--spatial-basis`、`--nextgen-models`、`--pa-metric-selftest`、`--spatial-lab-core`、`--spatial-lab-binaural`、`--spatial-corpus-core`）与 `package.sh` 自带检查（链接 SDK 主版本一致、不链接 `MusicUnderstanding.framework`、canonical 4 预设往返）——`package.sh --dmg` 内部 24 项全部通过（两次完整打包均 `PACKAGE_EXIT=0`），独立单跑 24+5 共 29 项亦全部通过。
  - 5 个 CI 套件 `--render-14 --directional-room --lcr --adaptive-dsp --stream-tests`（`publish.yml` 已同步删除 `--diffusion`/`--refinement`/`--separation` 与 `Jacket-F-Focus.json` 参数）。
  - `bash Scripts/check-portable-development.sh`（已移除 `LateSendBudget` 项，其余 12+ 项 portable swiftc 自检全部通过，`PORTABLE_EXIT=0`）。
- **UI 离屏快照与缩放自检**（均在 `/tmp` 独立 Bundle ID 的 `.app` 副本上运行，绝未污染用户 `app.jacket.audio` 偏好，未触碰用户正在运行的 Jacket）：
  - 检查空间调校 4 个菜单（简洁/进阶/专家）、双耳渲染简洁卡、头动追踪简洁卡（灵敏度滑块直接可见）、LCR 专家卡、Apple 房间进阶页（过滤后仅剩 6 个真实生效控件）：顶部菜单与「探针与评测」同款 segmented 样式，无 L 编号徽章，无 PHASE / 五方向 / NMF / 精修入口，房间引擎仅 2 项（注：离屏窗口非 key window，开关滑块显示为 AppKit 非激活灰色，选中状态以信号链文字/数值/「生效中」徽章核对无误）。
  - `JACKET_SETTINGS_RESIZE_SELFTEST`：`pass: true`，可自由缩放 1360×900 / 940×620，`minSize` 880×540，`maxSize` 无上限，播放风暴期 `SpatialStudioView.body` 重跑 0 次。
- **DMG 与交付物**：
  - DMG 文件：`Jacket-0.18.1.dmg`（内附 `Jacket.app`、`精选预设/` 4 个 JSON 与 `预设说明.md`）；SHA256 与打包脚本门禁结论在最终交付消息与外层工作报告中给出（SHA256：`5c32b72fa4f2829a88f909b70da3526d5580a34acf5cef52af7c647bb4067968`）。
  - `Jacket-0.18.1-Presets.zip`：只含 canonical 化后的 4 个内置预设与 `README.md`（内容与 `预设说明.md` 相同；用 ASCII 文件名避免 Info-ZIP 不写 UTF-8 标志导致跨平台文件名乱码）（不再混入旧 M/N/015 实验预设或已删参数）。
