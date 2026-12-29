# Jacket 0.17.1（Build 91，`kimi` 分支）

本版本聚焦于三件事：厘清空间音频 DSP 层级并彻底重做设置中心；把「空间探针」扩展为带评测、寻优与留出验证的闭环机制；输出两组经过数字域评测的内置 JSON 预设。

## 0.17.1 热修（窗口缩放与设置/主界面流畅度）

- 设置窗口支持自由拖拽边缘/角落缩放、最大化与全屏（`Settings` scene `.windowResizability(.contentMinSize)` 加 `NSWindow` `styleMask` / 最大最小尺寸 KVO 守护，防止 SwiftUI 偏好窗口控制器剥掉 `.resizable`），默认初始尺寸调大到约 1120×780，最小 880×540；去掉空间调校、探针中心、主页和预设页 760 pt 的最大宽度限制，放大窗口即可同屏看到更多参数与更宽滑块。
- 修复设置页在播放/头动追踪时卡顿、进而抢占主界面滑动的问题：旧版 `Form` 是 AppKit 懒加载行，新版此前用 eager `ScrollView { VStack }` 一次性实例化全部 11 张层级卡与 100+ 参数行及房间衰减图表；现改为真实交互时 `LazyVStack`（快照模式保留 eager 以输出完整 PNG）。
- 用非观察句柄 + `Equatable` 反应式快照 + `.equatable()` 隔离 `AudioPlayer` 的 10 Hz `currentTime` 与头动状态发布对 `SpatialStudioView`、`SoundHomeView`、`SpatialLabCenterView` 及其子表单、`ListeningPresetView` 的整树重算；实时状态字符串移到极小的局部订阅叶子视图；`FilterResponseView`、`SpatialStage`、`RoomDecayPreview`、`EarlyReflectionPreview` 等图表视图加 `.equatable()` 避免播放时无意义重绘 Swift Charts。

## 设置中心重做

- 新的侧栏结构：「聆听」（声音主页、参数预设）、「空间与测量」（空间调校、探针与评测）、「设备与信号」（输出与电平、升频与滤波、外部输入）、「系统」（播放诊断、外观、关于）。
- **声音主页**：一键目标卡（原声直通 / 宽场外部化 / 保真还原 / 沉浸包围）、5 个宏观听感旋钮（声场外化与宽度、主体聚焦与清晰度、环境包围量、房间湿润感、低频紧实度）、L0–L10 实时生效链路图与静态参数健康提示。
- **空间调校**（原「空间音频」）：简洁 / 进阶 / 专家三层视图；11 个层级卡按信号流排列，标明生效/部分生效/旁路/回退状态与当前未生效参数的具体原因，常见陷阱提供一键满足条件按钮。
- **统一空间草稿**：跨页面共享草稿，底部固定栏显示本次改动属于实时参数、重连渲染器还是重新准备曲目；预设页、探针页可写入草稿而不自动改播放；头动校准不再因草稿未应用而被锁死。
- **全文参数搜索**：侧栏可同时搜通俗中文与英文术语，命中后直接跳到对应层级与控件行并高亮；旧页面 ID（`advanced`、`probe`、`basic`、`levels`）自动迁移。
- 「输出设备」与「电平与响度」合并为「输出与电平」；「升频与滤波」增加 4 个一键质量预设卡，保留全部滤波参数与实测曲线；自定义 HRIR/BRIR/HpTF、起播策略、独听试听、链路诊断、外部输入和预设库备份恢复全部保留。

## DSP 层级模型

新增 `SpatialDspHierarchy` 与 103 项参数目录：把端到端处理链划分为 L0 解码、L1 升频 SRC、L2 干声静态电平、L3 主/环境分解、L4 精修与乐器辅助、L5 环境发送与分频、L6 前方布局与几何、L7 房间声学、L8 双耳渲染、L9 头动与听者姿态（侧向作用于 L8）、L10 余量与后级限幅。UI、静态体检、寻优无效参数过滤共用同一份 `inactiveReasons` 判定。

详见 [DSP 层级与设置说明](DSP-Hierarchy-and-Studio.md)。

## 空间探针与评测寻优（Spatial Lab）

「探针与评测」升级为 4 个页签：**体检与对比**、**统筹寻优**、**方向与标定**（保留全部原方向扫描、模拟转头对照、JSON 导入校验、声像分配/去相关/外部化网格标定）、**链路检查**（保留 `SpatialAudit` 与 Apple 72 点脉冲测试，新增生效摘要与分阶段明细）。

- 多维客观指标：P/A 分解真值 SDR / Gram LSR / DSR / 纯度泄漏 / 互补闭合，1/6 倍频程等响频响偏差、梳状残差、谱谷、宽带斜率、高频变化、瞬态 crest 损失，以及基于 13 向 HRTF 基 NNLS 的方位误差、聚焦能量占比、侧后环绕包裹占比，窗口 DRR/C80/RT60 与单声道抵消指标。
- 统一硬安全门：非有限采样、真峰超限、P/A 闭合异常、严重反相抵消或静态冲突任一发生即判定不通过，不参与排名前列。
- 统筹寻优漏斗：按 `SpatialDspHierarchy` 剔除无效基因 → Stage 1 大规模初筛（P/A 指纹缓存与解析模型）→ Stage 2 真实 Apple 双耳离线复评与坐标模式搜索 → 冻结 → 未参与调参的留出种子/角度/PAR 验证。
- 崩溃与进程隔离：协调器 + `posix_spawn` 同进程组 worker（4 路并行离线渲染），取消/超时整组 `SIGKILL` 杀净；worker 异常时协调器自动补测；进度实时原子写入。
- 所有测量在独立 `JacketAnalyzer` 进程离线执行，不出声、不占用输出设备、不开摄像头。

方法与边界详见 [空间探针与评测寻优机制](Spatial-Lab-Evaluation.md)。

## 内置 JSON 预设

随包内置 6 个预设（App 内「参数预设」顶部一键应用/载入草稿；DMG 根目录「精选预设」文件夹内附同名 JSON 与说明；源码位于 `Resources/Presets/`）：

| 预设 | 方向 | 核心算法与空间结构 | SRC / 电平 | 统一外部化分 | 统一保真分 |
| --- | --- | --- | --- | ---: | ---: |
| `EXT-1.json`（EXT-1 · 通透宽场外部化） | 外部化 | Wiener P2 · 世界坐标环境床 · 极轻 Apple 小房间 | Jacket 2× Halfband 线性相位，峰值余量开 | 80.7 | 84.0 |
| `EXT-2.json`（EXT-2 · 侧后沉浸包围） | 外部化 | Wiener P2 · 分频扩散 · 分频镜像 + 低电平独立晚场 | Jacket 2× Halfband 线性相位，峰值余量开 | 81.4 | 76.9 |
| `EXT-3.json`（EXT-3 · 自然房间纵深） | 外部化 | Wiener P2 · 分频扩散 ±129° · 小房间 Apple Reverb · 高起音保护 | Jacket 2× Halfband 线性相位，峰值余量开 | 79.8 | 77.9 |
| `FID-1.json`（FID-1 · 算法保真最优） | 保真 | Wiener P2 · ±98° 侧后点源 · 关闭人工房间 | 原生采样率（不升频），峰值余量开 | 74.3 | 81.2 |
| `FID-2.json`（FID-2 · 温和交叉馈送） | 保真 | 独立 Crossfeed −20 dB / 0.41 ms / 2.3 kHz | 原生采样率（不升频），峰值余量开 | 59.4 | 62.5 |
| `FID-3.json`（FID-3 · 精细解析还原） | 保真 | Wiener P2 · 低电平环境床 · 关闭人工房间 · 无 NMF/WPE | 原生采样率（不升频），峰值余量开 | 74.1 | 83.7 |

全部 6 个预设均通过各自搜索的留出集验证（`heldOutConfirmed = true`）。完整统一对比表、留出记录与复现数据见 [`Resources/Presets/README.md`](../Resources/Presets/README.md) 与 `Docs/Benchmarks/preset-sweeps/`。

## 验证与构建

新增自动化检查：

- `JacketChecks --spatial-lab-core`：11 层顺序与 inactiveReasons、103 参数目录完整性、宏观旋钮映射不变量、搜索与旧 ID 导航、寻优基因活跃性（122 项断言）、静态体检器修复、评分硬门与单调性、Gram 符号自检、HRTF 基 NNLS、P/A 提取闭合与纯度、SRC 实测选型，以及全部内置预设 JSON 的导入导出往返、便携字段清理与电平安全门。
- `JacketChecks --spatial-lab-binaural`：真实离线 Apple 双耳区分度（干声 vs 外化 vs 重混响的音色/外部化/分离差异）、PHASE 安全回退、纯 CPU 寻优确定性重复与留出验证。

两条检查已加入 `Scripts/package.sh` 打包门禁与 `.github/workflows/macos-checks.yml`（`kimi` 分支推送也会触发 CI）。

已知边界：

- 数字域分数是双耳与 DSP 代理指标，不能代替个人耳机 HRTF、频响与佩戴下的等响盲听；建议试听确认后再固化个人默认。
- 外部实时输入仍使用因果在线分解（不支持 NMF/WPE、独立中置/五方向、多分辨率、模型版本子选择与 Music Understanding），预设应用到实时输入时会自动按其规则降级并在界面说明。
- PHASE 仍为实时实验后端，不支持 WAV 导出、镜像/独立晚场房间与 Apple 后级限幅；内置预设全部避开 PHASE 与不可导出的配置。
