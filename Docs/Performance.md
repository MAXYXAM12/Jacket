# Jacket 0.10.0 · 升频与起播测试 / SRC and startup

测试环境为 Apple M4 Pro，14 核 CPU、24 GiB 内存、macOS 27.4，arm64 Release。所有输入均由测试程序生成，未播放音乐或访问输出设备。用 `zsh Scripts/bench.sh` 重跑当前配置。参阅 [原始测量](Benchmarks/measurements.txt)、[CPU 并发对照](Benchmarks/cpu.txt) 和 [试听指南](Listening.md)。

本页保留 v0.10.0 的测量基线。当前分支的滤波器和 Apple 预设详见 [SRC 实测](SRC.md)。

## 2× 升频

Apple 路径使用 [AVAudioConverter](https://developer.apple.com/documentation/technotes/tn3136-avaudioconverter-performing-sample-rate-conversions) 的回调转换接口。显式设置 [Mastering](https://developer.apple.com/documentation/audiotoolbox/1559923-sample-rate-conversion-complexit)、最高质量、normal priming、关闭抖动。由转换器按需拉取输入，持续处理到目标帧数或文件结束。这里测量的是这个配置，无法推断系统混音器、音乐 App 或其他播放器的设置。

Jacket 路径使用线性相位 Kaiser 窗多相 sinc FIR，按 150 dB 阻带设计目标、0.01 dB 纹波约束求解。下表增加 20 kHz 通带版本，避免只比较两种不同的高频取舍。两条路径均读取相同的居中 0.5 脉冲，在交付的 Float32 PCM 上做 131072 点双精度 FFT，关闭增益处理和空间渲染。2× 插值的增益为 2，因此参考幅度为 1。

| 输入 kHz | 转换器 | 20 kHz 增益 dB | 首个 −3 dB 点 kHz | 0–18 kHz 镜像区最大值 dB | 响应跨度，输出样本 | 准备 30 s 耗时 ms |
|---:|---|---:|---:|---:|---:|---:|
|44.1|Jacket 18k|−5.696|19.743|−150.65|179|144.8|
|44.1|Jacket 20k|≈0|20.883|−158.39|343|184.2|
|44.1|Apple Mastering|≈0|21.802|−151.92|1579|578.5|
|48|Jacket 18k|−0.325|20.687|−150.13|177|154.5|
|48|Jacket 20k|≈0|21.790|−148.70|253|176.1|
|48|Apple Mastering|≈0|23.731|−151.92|1579|629.7|

- 镜像区为输入采样率减去 18 kHz 至输入采样率，便于固定比较范围。数值接近 Float32 误差量级，不能据此推算模拟噪底、整个阻带或听感排名。
- 响应跨度取幅度不低于峰值 −100 dB 的首末样本间距加一。它不等于内部抽头数或端到端延迟。输出脉冲主峰均对齐，Apple 的对称响应符合线性相位低通的表现，无法由此确定其内部实现或位宽。
- 六组 0–18 kHz 的峰峰起伏均小于 0.000001 dB。Apple 保留更多接近原奈奎斯特频率的内容，响应跨度更长。Jacket 20k 在 20 kHz 同样保持平坦。升频不会恢复源文件中缺失的内容。
- 耗时来自 30 秒双声道测试 WAV 的三次准备中位数，包括解码、重采样、测量和写入缓冲。两轮 Apple 对照取首轮数值。滤波规格和实际耗时请在目标机器上复测。

## 首批音频与整曲耗时

180 秒 44.1 kHz 双声道 PCM WAV，协方差 P/A、NMF + WPE、四向扩散、乐器辅助。关闭整曲静态余量和响度归一化。每种组合在新进程中连续加载两次，第二次可复用活动曲线。单位为秒。数据是单次观测，文件缓存、系统负载和内容均会影响结果。

| 路径 | 首次就绪 | 首次整曲 | 重播就绪 | 重播整曲 |
|---|---:|---:|---:|---:|
|全局统计，原采样率|6.965|6.965|2.284|5.319|
|流式，原采样率|0.913|6.730|0.894|5.499|
|流式，Jacket 默认 2×|1.846|15.371|1.812|15.115|
|流式，Apple Mastering 2×|2.064|17.870|2.013|17.959|

首批就绪指主线程排队、启动音频设备和 HRTF 渲染之前的 PCM 就绪事件。流式首次交付约 11.98 秒。分解位于升频之后，因此 2× 时 P/A 和精修也会处理更多样本。流式计算改变了局部统计，无法保证与全局分析逐样本一致。表中冷启动数据来自先前允许乐器辅助延迟接入的实现；当前实现等待曲线确定后才交付音频，启用辅助的冷启动耗时需要重新测量。流式仍保留整曲播放缓存，长文件内存用量随时长增加。

## CPU 与 GPU

在固定输入上，只改变精修窗口并发数。6、8、10、12、14 路分别用时 7.277、5.895、5.419、4.727、5.010 秒，包含全局 P/A 与环境发送，不计解码和独立 Apple 分析助手。12 路时主进程 CPU 时间除以墙钟时间约为 9.19。默认按活动核心数减二、物理内存和采样率取上限，双倍采样率为较大频谱留出更多内存。这是本机负载下的选择。

FFT、矩阵乘和线性求解已调用 Accelerate。NMF 的秩为 4，WPE 使用小型复数方程组，窗口中还有多次依赖前一轮结果的更新。单独把一次小矩阵乘法交给 GPU，仍需考虑提交、同步和精度转换。测试环境的 Metal 设备探测返回空值，本版没有启用自定义 GPU 路径，也没有测出 GPU 加速比。后续实验应比较整批 NMF 更新的端到端耗时、分解结果和峰值内存，保留双精度 CPU 基线。

## English measurement notes

The SRC table compares the standard 18 kHz Kaiser design, a 20 kHz variant and Apple Mastering at maximum quality. Columns report input rate, converter, gain at 20 kHz, first −3 dB crossing, worst image response from input rate minus 18 kHz to input rate, span above −100 dB relative to the impulse peak, and median preparation time for 30 seconds of stereo audio across three runs. The symmetric Apple impulse is consistent with linear phase. Its internal design is undocumented.

The second table shows first PCM and full preparation times for cold and cached activity analysis, in seconds. Rows cover global native-rate analysis, windowed native-rate analysis, then windowed 2× Jacket and 2× Apple. Results exclude device startup and rendered audio. The optional windowed path uses local statistics and may begin before the activity timeline arrives. No custom GPU backend is enabled. Metal was unavailable in the test session.
