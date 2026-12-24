# Jacket 升频实测 / Sample-rate conversion

本页对应 v0.10.1。历史发行版的数据保留在 [Performance.md](Performance.md)。本次在 Apple M4 Pro、macOS 27.4 上使用 Release 构建，直接读取本地播放链交付的 Float32 PCM。测试不访问耳机口，也未作主观音质排名。

## 如何选择

| 目标 | 建议 | 需要接受的取舍 |
|---|---|---|
| 常规播放，保留至 20 kHz | Kaiser 20 kHz 线性相位 | 比默认 18 kHz 设计的振铃稍长 |
| 保留至 20 kHz，减小振铃时长 | Equiripple 20 kHz 线性相位 | 允许受控的通带波动，求解成本较高 |
| 尽量保留原采样点 | Halfband 20 kHz | 原奈奎斯特频率附近镜像衰减较弱 |
| 平滑的时域窗形 | Gaussian | 通常需要更多抽头，平滑窗形也可能带来更长的低电平振铃 |
| 保留更接近源奈奎斯特频率的内容 | Apple Mastering Max | 低电平振铃较长 |
| 减少主峰前的振荡 | 最小相位 | 后振铃与阶跃过冲可能增加，群延迟随频率变化 |

## 44.1 → 88.2 kHz

以下 Jacket 五项均为 20 kHz 通带、线性相位、150 dB 阻带设计目标。另见 [56 组播放输出数据](Benchmarks/src-matrix.csv)，包括 48 → 96 kHz、18 kHz 设计、三种相位和两种短插值。

| 配置 | 20 kHz 增益 dB | 前 T60 ms | 后 T60 ms | 阶跃过冲 | 0–20 kHz 对应镜像峰值 dB |
|---|---:|---:|---:|---:|---:|
| Kaiser | 0.000 | 1.179 | 1.179 | 13.48% | −153.85 |
| Equiripple | −0.001 | 1.020 | 1.020 | 13.38% | −156.16 |
| Apodizing | 0.000 | 1.054 | 1.054 | 13.48% | −148.68 |
| Gaussian | 0.000 | 1.508 | 1.508 | 13.49% | −151.82 |
| Halfband | 0.000 | 0.805 | 0.805 | 13.64% | −149.17 |
| Apple Mastering Max | 0.000 | 3.628 | 3.628 | 13.65% | −151.92 |
| Apple Mastering High | 0.000 | 2.324 | 2.324 | 13.63% | −151.81 |
| Apple Normal Max | −8.227 | 0.612 | 0.612 | 12.83% | −135.60 |
| Apple Minimum Phase Max | −0.092 | 0.079 | 8.537 | 24.11% | −147.64 |

- 输入是 32,768 帧双声道 PCM。第 16,383 帧处左声道为幅度 0.5 的脉冲，右声道从 0 跳变至 0.5。关闭空间处理、峰值保护和响度归一化。过冲基于输出采样点，相对于输入阶跃高度计算。
- T60 表示距主峰最远、振幅绝对值仍达到主峰 0.1% 的采样点与主峰的时间间隔。CSV 中 peakOffset 以标称事件位置为基准，单位为输出采样点。两者均无法单独预测可闻性。
- 镜像峰值取 65,536 点双精度 FFT 中从输入采样率减去 20 kHz 到输入采样率的最大增益。该指标只涵盖特定输入带宽。设计校验针对 Float64 系数，应用交付的 Float32 样本在约 −150 dB 附近受舍入影响。
- Halfband 的阻带从输入采样率减去通带边缘开始。44.1 kHz 输入时，18 kHz 设计的阻带从 26.1 kHz 开始，20 kHz 设计的阻带从 24.1 kHz 开始。给 18 kHz 设计输入 20 kHz 内容，镜像位于过渡带内，实测峰值约 −41.8 dB。想保留 20 kHz 时应选 20 kHz 设计。
- 线性和三次插值的 T60 很短，但同一镜像指标只有约 −7 和 −8 dB，适合作为对照。

## 工程变化

- 从正向脉冲生成多相系数，统一整曲、分块与响应图的时间顺序。最小相位使用补零 FFT 与实倒谱因果化，混合相位串联线性与最小相位两级，每级分别分配衰减预算。混合相位的过渡带形状也会改变。以 Kaiser 18 kHz 为例，线性、混合和最小相位在 20 kHz 的增益依次约为 −5.69、−11.49、−5.69 dB。
- 44.1 kHz 输入下，Kaiser 18 kHz 最小相位的前 / 后 T60 由 v0.10.0 的 8.231 / 0.079 ms 改为 0.068 / 1.417 ms，混合相位由 9.410 / 0.057 ms 改为 0.351 / 1.043 ms。
- Equiripple 通过 Lawson 迭代加权最小二乘近似等波纹设计，使用 Accelerate QR 分解。旧偏好中的算法标识继续兼容。线性相位主峰与标称输入事件对齐。
- 频响校验使用密集 FFT 网格并额外计算精确的通带与阻带边缘，同时限制过渡带增益。未通过的设计只返回诊断，不交给播放链。图表按 44.1 或 48 kHz 的参考音源绘制，参考音源选项不会改变播放采样率。
- Apple 三种算法共提供四个预设。Mastering Max 与 High 只在质量参数上有区别。旧版 Apple 开关迁移至 Mastering Max。Apple 转换出错且尚未开始空间处理时，可回退至默认 Kaiser 线性相位，状态栏会给出提示。

## 时钟与空间处理实验

默认按时钟族输出。选择按设备保存的 96 kHz 偏好后，驱动必须报告支持该采样率。44.1、48、88.2、96、176.4、192 kHz 输入依次采用 320/147、2、160/147、直通、80/147、1/2。其余输入沿用原策略。Jacket 的 2× 专用算法遇到不兼容的转换比例时改用线性相位 Kaiser。选用 Apple 时由系统转换器处理。该偏好只影响本地播放，关闭升频后失效。

新 Apodizing 在 sinc 上施加升余弦响应对应的时域因子，过渡带宽度取可用区间的一半，另用 Kaiser 窗截断。它与旧实验预设的系数不同。18 kHz 通带、150 dB 设计目标、44.1 → 96 kHz 时，Float64 对齐脉冲的单侧 T60 从 Kaiser 的 0.688 ms 缩短到 0.615 ms，每相抽头从 115 增至 233。其他脉冲相位和实际 DAC 结果可不同。四项缓存复用通过校验的设计，避免相同设置切歌时重复解算。

在引入中央声像保护前，用 2 秒确定性测试信号和自适应参考配置，对比先升频再分解与先分解再升频。只比较 HRTF 之前的两条直接声通道，两端各舍弃 4096 帧，按前者的能量归一化。88.2 kHz 和 96 kHz 下两路处理结果的差值分别为 −78.01 dB 和 −37.44 dB。此实验包含采样率改变带来的分析窗变化，不能据此判断音质，默认保留先升频的顺序。

单独运行 `JacketChecks --output-audit` 可只读查询 HAL 标称、虚拟和物理流采样率。相等只能排除这些观察点间可见的速率不匹配。DAC 内部滤波、模拟噪声和失真仍需外部测量。测试环境未枚举出 Core Audio 输出设备。

## 复测 / Reproduction

使用支持项目的 macOS SDK，在仓库根目录执行以下命令。测试不调用音频设备。

```zsh
swift build -c release -debug-info-format none
bin="$(swift build -c release -debug-info-format none --show-bin-path)"
"$bin/JacketChecks" --sweep-src
"$bin/JacketChecks" --compare-all-src
"$bin/JacketChecks" --dsp-only
"$bin/JacketChecks" --apple-src
"$bin/JacketChecks" --library-clock
"$bin/Jacket" --album-fixture /tmp/Jacket-grid-$$.png
```

The sweep verifies 1,708 combinations of rate, passband, rejection, phase, design method and supported factor. The CSV uses synthetic impulses and steps measured at the Float32 playback boundary. T60 is measured separately before and after each peak at 0.1% of its magnitude. Image levels cover only the input band up to 20 kHz. The app validates the Float64 kernel over its specified bands and checks transition gain before rendering. Numbers near the Float32 precision limit cannot establish an audible ranking.

The mixed-phase cascade can change the transition response as well as phase. Halfband keeps the original samples but relaxes rejection near the source Nyquist frequency. The Apple presets use AVAudioConverter with normal priming and dithering disabled. Mastering High and Max are different quality settings of the same algorithm. These measurements do not characterize the system mixer or Apple Music.
