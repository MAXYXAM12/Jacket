# Jacket Next 的 R9 原生对象链路

本文描述 R9 默认行为。后续可选实验及其限制见 [R11 与 R12 研究记录](R11/README.md)。

在「设置 → 空间音频 → Jacket Next」选择「R9 动态对象」，再点「应用更改」。已有配置保留原来的模式。「R10 三路」仍可用于对照。播放器和下面的命令行工具均使用 Swift、Accelerate 与 Apple AVFAudio。播放和导出不启动 Python，不需要安装模型服务或 h5py。

## 从 PCM 到双耳输出

| 环节 | 对应源码（Sources/JacketCore） | 行为 |
| --- | --- | --- |
| 时频分析 | R9Signal、R9Fallback | 48 kHz 分析时钟，1024 点 STFT、256 点步长。多分辨率起音与 HPSS、左右时差对齐、预测晚期成分等用于回退分析。 |
| 轨迹与身份 | R9Tracking、R9Grouping、R9Pair、SceneEncounter | 检测多峰，以声像和频谱关联各帧，补全轨迹并尝试跨频带重组。成对交会使用频谱投票或 R9 交会网络，复核公共漂移。 |
| 混音模型 | R9Factors、R9Static、R9Inverse、R9PriorWeights | 静态空间拟合、动态谱因子、R7 时频功率修正网络、全秩空间协方差、联合 EM 和多通道 Wiener 重建。由场景选择求解方法。 |
| 发送与保护 | R9Route | 将每个可发送声像旋转到自身的中侧坐标，在 570–8300 Hz 提取中心与两侧分量。重投影后从原采样率的双声道底层扣除，检查重新相加的误差。 |
| 渲染 | R9Apple | 中心、侧向分量和底层两声道作为独立点声源，每约 5 ms 更新位置。整组接受相同的水平偏移与仰角。检查播放器和连接目标的 HRTF HQ 设置，失败时抛出错误。 |
| 播放与导出 | AudioPipeline、AudioPlayer、SpatialWAVExport | 本地文件在准备阶段生成双耳缓冲。播放和导出使用同一准备路径，避免再次经过空间渲染。 |
| 递推估计 | R9Factors.Online、R9Live | R9-online 只改变新交会分支的功率估计。独立 Live 内核接收 48 kHz、每块 256 帧的 PCM 和外部方位，输出每个对象与残差。对齐延迟 768 帧，结束补三块零。 |

**分析对象和可移动的组需要区分。** 交会身份不确定时仍可以查看估计轨迹和分轨，整段对应的声音保留在立体声底层。通过门槛的同频交会也可能只给一个组号。底层仍通过左右虚拟音箱渲染。「对象发送」为零可听双音箱基线，「侧向展开」为零可听单点版。原始 PCM 直通需要关闭空间处理。

**范围与代价。** 轨迹步长为 2560 个分析采样。每块 8 秒，相邻块重叠 0.96 秒，在重叠区域按波形相关性与声像距离连接编号。单次实验最多 24 秒。更长曲目使用 22.08 秒的场景、0.96 秒交叠和固定头位，跨场景重新编号。整曲准备需要等待，内存占用还包括播放器的整曲 PCM。外部实时输入走双音箱。Live 只负责分离，尚无实时因果追踪。此处移植范围是 R9 和 R9-online 的推理、路由、渲染及运行时权重。训练、历史求解器消融、旧 Python NPZ 格式和前几版网页不属于播放器运行依赖。

## 在 Mac 上验证

在仓库根目录，用 Xcode 的 Swift 工具链运行。输出目录必须尚不存在。

```bash
swiftc -O -whole-module-optimization Sources/JacketCore/{R9*,SceneEncounter,SceneWeights}.swift Scripts/R9Lab.swift -o /tmp/r9lab
/tmp/r9lab --check-hq
/tmp/r9lab input.wav analysis --start 0 --seconds 12 --analyze
/tmp/r9lab input.wav listening --start 0 --seconds 12 --scene --compare
```

打开 analysis/tracks.html 查看轨迹、可控组和交会得分。只有当可控组含 1 时，才可用以下指令把组 1 向右移动 15° 并设为 10° 仰角。播放器提供全局发送和展开，逐组编辑在命令行中完成。

```bash
/tmp/r9lab input.wav moved --place 1 15 10 --compare
/tmp/r9lab input.wav online --solver R9-online --analyze
```

- 输入为双声道，支持 44.1、48、88.2、96、176.4、192 kHz。默认前 12 秒。可用 `--width 45`、`--yaw 0`、`--send 0.85`、`--spread 1` 修改半夹角、固定头向、发送与展开。
- 默认渲染只写一份 binaural.wav，峰值超过 −1 dBFS 时整体衰减。report.json 记录输出增益、轨迹、实际观测、求解器、EM 目标、分组与重混误差。图中的轨迹使用归一化声像位置，正值在右。
- `--compare` 另写原音、双音箱与单点 WAV。tracks.html 依全段 RMS 调节试听音量，保留切换位置。此功能只供快速比较，不具备盲测、响度标准化或采样级同步保证。
- `--scene` 另写每块 48 kHz 分析声像和直达声、原速率立体声底层，以及每条实际发送声源的单声道 Float32 小端文件。未发送的分析声像不得再次叠加到底层。输出可能包含原始录音，请妥善保存。

## 回归指标如何解释

工作流 .github/workflows/next-r10.yml 运行原生探针、Apple HQ 自检、命令行检查和 JacketChecks。Scripts/R9Fixtures.py 用 NumPy/SciPy 重建 6 类、每类 16 个种子的双源合成输入。Scripts/R9Reference.json 保存 Lab R9 的参考值，来自 bench9.sample、route8.analyze 和 v9/holdout.csv。独立真值文件仅由评分函数读取。

1. R9Parity 逐段检查求解器、控制编号、对象通道数、交会得分、每个声像的 19 个双声道采样点、声像与底层 L2 范数、重混误差。96 段的参考分布为底层 60、合组 4、分开控制 32。
2. 对上述双源输入，评分按参考位置、可见性和有效帧配对，计算每源相对 L2 波形误差并在段内平均。直达声指标比较两路估计之和与两路干净源之和。原型的两个中位数分别为 27.78% 和 8.27%。两者都在渲染前计算，包含被保留在底层的估计。
3. 重混误差衡量对象与底层能否重新合成输入。播放和导出的一致性检查比较准备后的浮点 PCM 与读回文件。两者都不能证明头外感、音色或真实音乐偏好优于 P/A。Apple HQ 的耳间电平差和仰角差分也只检查渲染方向和响应。
