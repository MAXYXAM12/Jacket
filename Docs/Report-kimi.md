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
