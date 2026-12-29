# 空间探针与评测寻优机制（Spatial Lab）

适用版本：Jacket 0.17.0（`kimi` 分支）。入口：**设置 → 探针与评测**（或从「空间调校」右上角按钮进入）。

本次建设的目标是把原来只供人眼读曲线的「空间探针」升级为闭环机制：

```text
参数与算法组合 SpatialSettings / ListeningPreset
        │
        ▼
评价与检验（静态层级体检 + P/A 分解真值指标 + Apple 离线双耳渲染指标 + HRTF 基 NNLS 空间投影）
        │
        ▼
统筹寻优（排除无效基因 → Stage 1 大规模初筛 → Stage 2 双耳实测 + 坐标模式搜索 → 冻结 → 留出集验证）
        │
        ▼
导出 JSON 预设 / 写入空间草稿 / 生成等响对照候选（保留人工试听确认环节）
```

## 1. 探针中心的四个页签

| 页签 | 锚点 | 内容 |
| --- | --- | --- |
| 体检与对比 | `lab:checkup` | 零渲染静态参数体检（即时刷新、一键修复）+ 多候选数字域体检打分（草稿、已应用、内置预设、我的预设库任意勾选对比）、排行榜、并排指标表、六维评分条、原始测量展开、报告/预设 JSON 导出 |
| 统筹寻优 | `lab:optimize` | 目标（外部化 / 算法与保真最优 / 均衡，可自定义五维权重）、预算档位（快速 / 标准 / 深入）、后端与采样率、是否锁定布局、允许布局、是否探索 NMF/WPE、是否优选 SRC、是否启用 Apple 双耳离线渲染；进度实时显示；结果区分基准、开发集与留出集 |
| 方向与标定 | `lab:probe`（方向扫描）/ `lab:grid`（声场与房间标定） | 完整保留 0.16.4 探针能力：ILD/ITD/IACC/双耳增益方向曲线、1/6 倍频程双耳频响与高频凹陷、设为对照、模拟转头与静止声源对照（区分“同一世界方位”与“同一相对方位”）、严格校验的方向扫描 JSON 导入导出；声像分配 ILD 反查误差、去相关 IACC 曲线、外部化房间网格与「写入草稿」（写入共享草稿，不直接改播放） |
| 链路检查 | `lab:audit` | 当前草稿的 L0–L10 生效摘要、`SpatialAudit` 预双耳分阶段能量与接缝保留率与五方向折叠误差（草稿变化即丢弃过期结果）、`SignalProbe` 分阶段明细表、Apple 标准 72 点脉冲测试与复制/导出 |

所有耗时测量都通过 `AppleWorker.runSpatialLab` 启动独立的 `JacketAnalyzer probe-lab` 子进程执行：

- `probe-lab` 是协调进程（首行 `setpgid(0, 0)` 成为进程组组长），按批次把候选切分给最多 4 个 `probe-lab-worker` 子进程并行渲染；每个 worker 内部在 MainActor 串行调用 `SpatialRenderer`，但不同进程真正并行使用多核。
- **进程组与退出清理**：macOS Foundation `Process` 默认把子进程放进各自的进程组（PGID == worker PID），仅调用 `kill(-协调进程PID)` 会漏杀 worker。协调器因此使用 `posix_spawn` 并显式指定子进程 PGID 为协调器所在进程组，同时自行 `waitpid` 回收。取消任务或超时时，`AppleWorker` 向整个进程组发送 `SIGKILL`，协调器与所有渲染 worker 一起终止，不留孤儿进程。
- **故障隔离与补测**：单个候选渲染抛错只会生成该候选的 `failedOutcome`（安全门不通过并写明原因），不会影响同批其它候选；worker 子进程异常退出时协调进程自动在进程内补测该切片。任务结果与进度（`<报告路径>.progress.json`）均采用原子写入。
- **交互不中断**：探针会话与 `SpatialLabViewModel` 都是 `SettingsView` 级别的 `@StateObject`，切换页签或切去预设页再回来，任务不会中断，对照也不会丢。标定磁盘缓存键继续包含 OS build、架构、链接 SDK、后端、采样率和快/精模式。

## 2. 指标口径与符号约定

所有候选统一用 `SpatialScoreCard.make(from:hasGroundTruthPA:staticChecks:)` 计算子分数，保证「体检页」「寻优页」「离线 CLI」分数完全一致。

### 2.1 P/A 分解真值指标（关键口径修正）

Jacket 的空间路由是**交叉淡化叠加**结构，而不是分轨播放器结构：

- 分解器先给出互补对 `P_decomp + A_decomp = x`；
- 随后 `ResidualRouting` 把残差 `y` 按有效发送 `mGain = midSend * blend`、`sGain = sideSend * blend` 缩放为 `sentAmbient` 送往环境总线，再计算 `front = x − sentAmbient`。

因此**送往环境的比例小于 1 时，未送出的那部分残余本来就留在前方**。如果把交叉淡化后的前方总线直接当“纯主声分轨”去对 `pTrue` 算波形 SDR，会把所有正常部分发送误判成“主声混进大量环境”（初版评测中该误测使所有候选 SDR 只有约 1.8 dB、分离分全部 0 分）。

本引擎的做法是把两类问题分开评价：

1. **分解器分离能力**：在评测提取副本上令 `blend = midSend = sideSend = 1`（`Sender` 初始 `mGain = sGain = midSend × amount = 1`，无 45 ms 斜坡瞬态），此时 `route` 是恒等映射，`SpatialPreprocessor` 输出的 `buffers[0/1]` 与 `routed[0/1]` 精确等于分解器的互补输出 `P` 与 `A`（`P + A` 与输入最大误差实测约 `1.5e-8` 量级，来自 Float32 舍入）。这一口径与分解器直接输出逐位一致（已用对照脚本验证 `sP/sA` 完全相等），且与候选的 `blend/midSend/sideSend` 解耦，使 P/A 结果缓存可以跨大量发送/几何候选复用。
2. **交叉淡化与发送比例的实际听感后果**：由第 2.3 节的端到端双耳渲染指标（等响频响差、梳状染色、IACC 偏移、方位反演、环绕包裹比例）如实反映，并在分离子分中加入 `ambientSendCompleteness`（有效 Mid/Side 发送均值）因子，避免“分解得好但几乎没送出环境”的搭配拿过高分离分。

合成真值素材（固定种子 LCG + Box–Muller，无任何非确定性随机源）：

- 4 种混合原型：居中元音共振峰人声、偏置弦乐主奏、左右硬偏双乐器、鼓组瞬态+贝斯；
- **PAR 定义为 `10*log10(E_primary / E_ambient)`（正值 = 前景强于环境）**，开发集取 `+4 ~ +6 dB`（前景比厅堂环境响 4–6 dB，符合常规音乐制作比例）；
- 环境声为粉噪频谱结构的宽带部分相干立体声对（相干参数约 0.30，带轻微 ILD 漂移与共享漫射分量），不是纯低频窄带噪声（低频纯噪声会被模型的低频保护按设计留在前方）；
- 纯环境刺激（测环境误入前方的比例 `ambientToFrontLeakDb`，越负越干净）与纯干声刺激（测干声漏入环境的比例 `dryToAmbientLeakDb`，越负越透明）；
- **预热窗裁剪**：3.6 s 片段完整送入分解器做全曲统计与 OLA，但 SDR/LSR/DSR 只在 `[0.6 s, 3.2 s]` 稳态区间计算（Stage 1 用 2.4 s 片段的 `[0.4 s, 2.1 s]`），排除启动与末尾收敛瞬态；
- 每项均计算波形 SDR（`primarySdrDb`、`ambientSdrDb`、`meanSdrDb`）与 `PrimaryAmbientErrorDecomposition` 的 Gram 投影指标（`ambientIntoPrimaryDb`、`primaryIntoAmbientDb`、`dsrDb`，注意分母为投影后目标能量 `u²gTT` 与仓库原定义一致，三者都是**负值更优**）以及 `paClosureMaxAbs`。

外部效度核对：修正口径后，在默认参数下测得 v1 `meanSdr ≈ 10.07 dB`、`LSR A→P ≈ −14.1 dB`，Wiener P2 `meanSdr ≈ 12.2 dB`、`LSR A→P ≈ −17.7 dB`（主声入环境泄漏较 v1 略增约 1.7 dB），经典 PCA `meanSdr ≈ 8.85 dB`，与 `Docs/PA-Comparison.md` 公布的排序与量级一致。这说明指标确实在测量模型的真实分离强弱，而不是测试夹具伪影。

### 2.2 空间与外部化指标（IR 探针与 HRTF 基 NNLS）

预先对每个（采样率、后端）在本进程内渲染 13 个方向的干净 Apple HRTF 基脉冲响应（方位 `-120, -90, -60, -40, -25, -12, 0, 12, 25, 40, 60, 90, 120°`，±90° 内走前方路由、±120° 走侧后环境点路由，统一截取起音后 80 ms 窗口），并预计算其 Gram 矩阵。

对候选的双耳脉冲响应计算基相关系数向量 `b`，用投影坐标下降求解非负最小二乘 `min_{w ≥ 0} || Σ w_j B_j − y ||²`（Gram 半正定，`w_i = max(0, w_i − (Gw − b)_i / G_ii)`，收敛快且无需额外基渲染）：

- **方位误差 `azimuthErrorDeg`**：左右前方声源各自 NNLS 能量重心的方位与期望方位之差的均值；左为负、右为正，左耳更响时 `ILD > 0`（已用单位测试确认符号约定）。
- **声像聚焦占比 `imagingFocusRatio`**：能量落在期望声源方位 ±15° 锥内的权重比例。
- **环绕包裹占比 `wrapAroundFraction`**：用独立的 L/R 白噪声刺激通过候选完整管线（含 P/A、扩散、房间），以 MIMO 互相关从输出估计各输入通道到双耳的 IR，投影到同一时域 HRTF 基，统计 `|az| ≥ 45°` 的能量权重占比。这样避开不同源频谱对频域模板拟合的偏置（实测干净直通双音箱 `wrap ≈ 0.005`、自适应参考 `≈ 0.24`、外化候选 `≈ 0.35–0.63`，单调符合物理预期）。
- **前向宽度与中央稳定**：`frontIldSpanDb`（左右前方源 ILD 差幅之和，干净 ±30° HRTF HQ 约 20.7 dB）、`centerIldAbsDb`（中置脉冲 `|ILD|`）。
- **房间衰减**：候选开启自身房间参数的前方脉冲 IR，按 onset 后 `[-0.5, 5] ms` 直达、`[5, 80] ms` 早反射、`[80, 640] ms` 晚场能量计算窗口 `drrDb`、`c80Db`，Schroeder 后向积分 T20 拟合 `rt60Seconds`（拟合点数与时间跨度不足时返回 nil，绝不编造）。

**低能量尾音陷阱处理**：干声脉冲在 80–350 ms 窗内接近数字静音，静音的 IACC 没有物理意义（直接算 IACC 会得到 0，反而像“极度去相关”）。因此只在晚场能量高于直达 −60 dB 时采用窗内 IACC，否则将晚场去相关分量置为保守高相干值 `0.95`，并混合连续音乐 IACC 项：`lateIacc = 0.6 × IR晚场IACC + 0.4 × 音乐IACC`，保证纯干声不会伪装成“超级外部化”。

### 2.3 音色透明与保真指标（连续音乐、响度匹配）

用确定性合成的音乐化片段（多声部旋律谐波、打击瞬态与伴奏背景）走候选完整准备与空间渲染管线（含 `tailFrames` 尾声预留、候选的 `outputLimiter` 与峰值余量/空间静态余量设置）。参考信号是把干声声部放到其真实世界方位、通过干净 HRTF HQ（无房间、无限幅、无额外余量衰减）渲染的理想双耳场景（每进程缓存一次）。

- 候选先做纯标量响度匹配（BS.1770 `LoudnessMeter.integratedLufs` 计算 `gain = 10^((L_ref − L_cand)/20)`），记录所需衰减幅度 `absLoudnessTrimDb`，**不在匹配时做硬限幅或削波**。所有频谱指标都在等响后的数组上计算，避免“把湿声/总电平开大显得更好”的捷径。
- `truePeakDbTP` 在匹配缩放**之前**用 `TruePeakMeter`（4 倍 sinc 过采样）测量实际渲染输出真峰，反映候选真实的余量与限幅配置。
- `spectrumErrorDb` / `spectrumP90ErrorDb` / `spectrumMaxErrorDb`：250 Hz 至 `min(12 kHz, 0.42·fs)` 的 1/6 倍频程带宽平滑频响与参考的平均绝对差（左右耳平均）/ 90 分位 / 最大值。
- `combResidualDb`（1–12 kHz 1/6 倍频程减去 1 倍频程趋势的 RMS）、`deepestNotchDb`（2–12 kHz 相对 1/3 倍频程包络的最大凹陷）来自 `PostHRTFProxies.analyze`；`slopeErrorDbPerOct` 为候选与参考宽带斜率之差绝对值；`trebleChangeDb` 为 8–12 kHz 平均电平增减。
- `transientCrestLossDb`：选取参考能量最高的 8 个互不重叠 40 ms 瞬态窗比较峰值/有效值比（crest factor）损失，衡量瞬态变钝程度。
- `musicIaccShift`：等响音乐窗口内候选 IACC（±1 ms 最大归一化互相关绝对值）与参考 IACC 的差绝对值。房间湿声或环境残余混入前方会改变音乐耳间相干度，把该项纳入 `imaging` 与非 P/A `sep` 扣分，可防止“大混响虽然糊掉结像但几何探针仍满分”的漏洞（修正前重混响双音箱 `imaging=100`，修正后按实际相干偏移扣分）。

### 2.4 电平与鲁棒性硬安全门

以下任一项失败，`safetyGatePassed = false`，加权总分直接为 `0`，UI 显示红底「安全门未通过」并排在排行榜末尾：

- 渲染出现任何非有限采样（`nonfiniteSamples > 0`）或离线渲染抛错；
- ~~双耳数字输出真峰超过 `+0.2 dBTP`~~（0.18.0 起移除：链路后级 Core Audio 有充足数字衰减时，超过 0 dBTP 的真峰不再判安全失败，`truePeakDbTP` 仅作参考展示）；
- P/A 互补重构最大误差超过 `1e-3`；
- 单声道折叠严重反相抵消（`monoLossDb < -18 dB`）；
- 静态检查中存在 `.error` 级冲突（例如残余级与发送级协方差同时非零、自定义 HRIR 与头追同时开启等）。

`monoLossDb = 10*log10(max(1e-6, 1 + ρ))`，其中 `ρ` 是左右耳零滞后互相关系数：完全不相关立体声（ρ=0）为 `0 dB`，双单声道（ρ=1）为 `+3.01 dB`，反相抵消趋近 `-60 dB`。因此它衡量的正是**超出自然立体声去相关之外的相位抵消损失**。

### 2.5 六维子分数（0–100）与目标权重

- **音色保真 `timbre`**：随 `spectrumErrorDb`、超阈值梳状残差/谱谷/斜率误差/8–12 kHz 变化/瞬态 crest 损失递增而扣分。
- **结像定位 `imaging`**：由方位误差、中置 `|ILD|`、前向 ILD 宽度、±15° 聚焦能量占比加分，并扣 `musicIaccShift`。
- **外部化与包围 `externalization`**：奖励低晚场 IACC（去相关）、高 `wrapAroundFraction`（侧后环绕能量），DRR 以约 10 dB 适中区间为峰值（纯干超高 DRR 与过湿低 DRR 都不给满分），并惩罚过高梳状染色。
- **分离纯净 `separation`**：自适应 P/A 激活时按 SI-SDR（0.18.0 起替代原始 SDR，避免整体增益差干扰）、A→P / P→A LSR、纯度泄漏、DSR 计算（0.18.0 同时移除了与分离质量无关的 `sendFactor` 奖励）；非自适应方案按 `stereoIsolationDb`（L→R / R→L 串音隔离度）、`musicIaccShift` 与梳状染色计算，并在 `notes` 明确注明口径差异。
- **空间稳定 `stability`**：主要由单声道抵消惩罚与过大静态衰减偏移决定。
- **电平安全 `safety`**：通过硬门后按单声道折叠裕量给分（`100 - max(0, monoLossDb + 3) × 3`），不再检查或奖励真峰余量；最终加权分 `weightedScore = Σ(w_i · sub_i) × (0.5 + 0.5 · safety/100)`，安全门未通过时返回 `0`。

三个内置目标权重（`SpatialScoreWeights.preset(for:)`）：

| 权重维度 | 外部化 `externalization` | 算法与保真 `fidelity` | 均衡 `balanced` |
| --- | ---: | ---: | ---: |
| 结像 `imaging` | 0.26 | 0.16 | 0.22 |
| 外部化 `externalization` | 0.28 | 0.04 | 0.20 |
| 分离 `separation` | 0.20 | 0.24 | 0.20 |
| 音色保真 `timbre` | 0.20 | 0.48 | 0.30 |
| 稳定 `stability` | 0.06 | 0.08 | 0.08 |

可以看到外部化目标也给了 **0.66 的权重在结像、分离与音色保真上**，契合“宽而探出头外，同时分离度高、透明且结像清晰”的要求，不会让纯湿声大混响靠单一维度取胜。

## 3. 统筹寻优算法与防过拟合协议

`Sources/JacketCore/SpatialOptimizer.swift` 实现了约束感知的漏斗式搜索：

### 3.1 搜索空间与无效基因剔除

- **离散结构模板**：按 `allowedLayouts` 和 `lockLayout` 生成候选结构模板（P/A 模型版本 v1 / P2 / APES、环境路由 `bed/points/multiband/diffuse`、前方布局 `.pair` 以及可选 `.five` / `.center`、房间开关与引擎 `jacket/apple/rays/calibrated` 组合、非自适应 `directStereo/crossfeed/msThree/ambienceBed` 等；`includeRefinement` 开启时额外加入 WPE/NMF 精修结构）。所有候选生成后立即 `normalize()` 并过 `SpatialPresetLinter` 过滤。
- **连续基因按活跃状态筛选**：每个模板的连续扰动向量只收录 `SpatialDspHierarchy.inspect` 判定为当前生效的参数（剔除死参数，例如非分频扩散下的 `diffusionAmount`、关房间下的 `lateRt60Seconds`、非 v1/未精修下的方向聚焦等——自检对每个基因断言其未出现在 `inactiveReasons` 中）。
- **发送修改只走有效值逆映射**：统一调用 `setEffectiveAmbientMidSend` / `setEffectiveAmbientSideSend`，保证另一侧有效值不被悄悄改动、不把 `blend` 误拉为 0。
- 预设输出自动附带 `withoutYawCalibration()` 去除本机偏航校准、`peakProtection = true`、`ceilingDB = -1.0`（静态整体衰减保护，不引入动态限幅抽吸）、`normalization = false`，保证导出预设开箱安全且无多余的关闭保护警告。

### 3.2 三阶段漏斗 + 冻结 + 留出验证

1. **Stage 1（纯 CPU 前级 + 解析代理初筛）**：用确定性种子做低差异/分层扰动生成候选池（快速约 120、标准约 320、深入 760 个基础池规模按模板与基因数自适应展开），按分解器有效指纹缓存 `paMetrics`（修正后指纹与发送比解耦，大量几何/发送变体共享一次分解结果）。按 `request.weights` 计算 Stage 1 目标函数并做归一化参数距离多样性去重，选出短名单（快速约 18、标准约 40、深入至多 `maxStage2Candidates` 默认 70）。
2. **Stage 2（全指标复评 + 坐标模式搜索）**：在短名单上运行与体检页完全相同的全量评测（Spatial Mixer 可用且允许时 = 真实 Apple HRTF 离线双耳 + 4 场景全量 P/A 指标；不可用时 = 纯 CPU 前级与解析代理并在 `methodNotes` 明确标注，绝不混充双耳实测）。随后对排名前 3 的独立链做坐标模式搜索（逐维按步长探测 ± 方向，成功则接受，失败步长减半），受软时间上限保护。不同批次由 4 个 worker 子进程并行评测。
3. **冻结与留出集验证**：
   - 排名、筛选和坐标搜索**全部只用开发集**（`devSeedOffset = 0`）；
   - 冻结 5 个参数距离去重后的入围者后，才在**未参与调参的留出集**上评测入围者与基准：更换随机种子（`devSeedOffset = 0x70012026`）、改变声像角度（如人声 +5°、弦乐 +21°、双乐器 −35°/+47°）、PAR 偏移以及定位探针角度 `+4.5°` 偏移；
   - `finalists` 与 `baseline` 都存放**同一留出集口径**的实测结果，可直接相减；开发集基准以 `基准（开发集）` 存入 `baselineCandidates`，`devTop` / `allScored` 标注为开发集结果；`notes` 中同时给出 `"开发集总分 X → 留出集总分 Y"`。
   - `heldOutConfirmed` 仅当留出集最佳入围者安全门通过且分数超过同口径基准时为 true；未超过也如实显示 `false`，不粉饰结果。

### 3.3 SRC / 滤波器实测选型（`optimizeSrc`）

空间参数在指定 `sampleRate`（默认 48 kHz）的离线 Apple 图内评测；预设的升频/转换器/滤波字段通过独立的实测脉冲与频响指标选型，不是摆设：

- Jacket FIR 候选（Kaiser 标准 18 kHz/150 dB/0.01 dB、高阻带 19 kHz/160 dB/0.002 dB、宽通带 19.5 kHz/140 dB/0.005 dB、最小相位 18 kHz/150 dB、Halfband 2× 19 kHz/140 dB）通过 `FilterDesign.verifiedKernel` 实测 100 Hz–18 kHz 通带峰峰偏差、FFT 阻带抑制以及实际插值脉冲主瓣（±0.5 ms）外等长窗前/后振铃能量比与抽头数。
- Apple SRC 候选（Mastering Max、Normal Max、Minimum Phase Max）通过 `AVAudioConverter` 实测 1 kHz/10 kHz 增益差、22 kHz 镜像抑制和脉冲对称主瓣外两侧最差振铃能量比。
- 代价函数：`cost = 10×纹波dB + 0.03×max(0, 140−阻带dB) + 0.04×max(0, 最差振铃dB + 32) + 最小相位附加惩罚 + 重采样基础代价(0.02) + 外部化原生率偏好项(0.6)`（fidelity 下原生率偏好项为 0，并列时优先原生率）。
- 选型过程和每个候选的实测指标全部写入 `methodNotes` 供核查。

## 4. 命令行与自动化复现

### JacketChecks 门禁（离线，不接输出设备、不发声、不开摄像头）

在仓库根目录构建后运行（确保 `JacketAnalyzer` 与 `JacketChecks` 同目录，标准全量 `swift build` 自动满足）：

```bash
swift build -c release
BIN="$(swift build -c release --show-bin-path)"
"$BIN/JacketChecks" --spatial-lab-core      # 约 1 s：层级/目录/宏观旋钮/搜索/基因活跃/体检器/评分门/Gram 符号/NNLS/分解闭合与纯度/SRC 选型
"$BIN/JacketChecks" --spatial-lab-binaural  # Spatial Mixer 可用时约 40 s：真实双耳区分度、PHASE 回退、纯 CPU 寻优确定性、留出验证；无组件时明确 SKIP
```

`Scripts/package.sh` 已把这两条加入打包前门禁；`.github/workflows/macos-checks.yml` 在 `kimi` 分支推送与 PR 时也会运行它们。

### JacketAnalyzer 子命令

- `JacketAnalyzer probe-lab <jobJSON> <reportJSON>`：运行 `SpatialLabJob`（`mode = "scoreOnly"` 多候选体检，或 `"optimize"` 统筹寻优），输出 `SpatialLabReport` JSON，进度写 `<reportJSON>.progress.json`。
- `JacketAnalyzer probe-lab-worker <sliceJobJSON> <outJSON>`：内部 worker 模式（由协调器调用，处理 `SpatialWorkerSliceJob` 并在 `<outJSON>.progress.json` 更新进度）。
- `JacketAnalyzer probe-lab-selftest <outJSON>`：运行快速自检（含 Spatial Mixer 可用时的双耳冒烟测试）并写出 JSON 摘要。

### 设置页离屏快照（视觉回归用）

Release 构建直接支持（不依赖 `DEBUG`，不写持久设置，进程退出前恢复 UserDefaults）：

```bash
JACKET_SNAPSHOT_PAGE=spatial JACKET_SNAPSHOT_TIER=expert \
JACKET_SNAPSHOT_ANCHOR="expert:primaryImagePreservation" \
.build/out/Products/Release/Jacket --settings-fixture /tmp/studio.png
```

支持环境变量：`JACKET_SNAPSHOT_PAGE`（兼容旧 ID）、`JACKET_SNAPSHOT_ANCHOR`、`JACKET_SNAPSHOT_TIER`、`JACKET_SNAPSHOT_QUERY`、`JACKET_SNAPSHOT_PRESET`（载入指定预设 JSON 到草稿）、`JACKET_SNAPSHOT_FIXTURE_LAB=1`（内存评测结果样例，用于无子进程时检查评分 UI）、`JACKET_SNAPSHOT_HEIGHT` / `JACKET_SNAPSHOT_WIDTH` / `JACKET_SNAPSHOT_LIGHT=1` / `JACKET_SNAPSHOT_METHOD` / `JACKET_SNAPSHOT_PHASE`。

## 5. 验证边界（必须如实告知使用者）

1. 探针与体检测量的是**本机 Apple Spatial Mixer 双耳渲染器的数字输出**与**合成素材上的 DSP 数值行为**。它无法确认个性化 HRTF 加载状态，不包含耳机单元频响、耳罩泄漏、佩戴差异，也不等价于任何主观偏好评分。
2. 合成素材上的 P/A SDR/LSR 衡量确定性场景下的分离与泄漏趋势；两路独立干声与扩散环境在局部立体声协方差上本就存在不可分辨性（`Docs/PA-Comparison.md`），高 SDR 不保证在任意真实录音上“分出人声轨”。
3. `imagingFocusRatio`、`wrapAroundFraction`、`lateIacc` 等是空间分布代理指标：更低的 IACC 或更高的环绕权重不自动等于更好听；外部化方向权重刻意把结像、分离与音色保真合计权重设为 0.66，就是防止用频谱染色或湿声尾音换取虚假的“空间感”。
4. 留出集验证防的是“在同一批种子和角度上搜出过拟合参数”，不能替代真人在自己耳机上的**等响随机盲听**。重要搭配建议先用「导出空间音频 WAV」或 `BlindTestKit`（仓库已有等响匹配与双盲会话工具）做盲听，再决定固化哪套预设。
5. SRC 选型基于脉冲与频响实测（阻带、纹波、振铃能量比、相位代价），未把 SRC 后的不同输出采样率重新代入 48 kHz 固定率双耳评分器；报告与预设说明中对此分开陈述。
