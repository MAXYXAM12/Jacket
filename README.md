<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128x128.png" width="100" alt="Jacket app icon">
</p>

<h1 align="center">Jacket</h1>

<p align="center"><strong>为 Mac 耳机听音而设计的原生 Hi-Fi 音乐播放器与开放式音频 DSP 实验平台</strong></p>

<p align="center">
  简体中文 · <a href="README.en.md">English</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/releases">Releases</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/issues">Issues</a>
</p>

**当前正式版：0.18.0（Build 100）** · Apple Silicon · macOS 14.2+

**[下载 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.18.0/Jacket-0.18.0.dmg)** · [发布说明与 SHA-256](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0) · [内置预设](Resources/Presets/README.md)

## 1. 关于 Jacket

Jacket 的名字来自 **MacBook headphone jack（MacBook 的 3.5 mm 耳机接口）**。项目从一个问题出发：不借助外置设备，能在 Mac 上把本地播放、滤波设计、耳机空间渲染做到什么程度？

Jacket 把**原生音乐播放器、可配置的升频滤波器和双耳空间 DSP** 放在一起。可以只播放原始立体声，也可以逐项启用处理，观察滤波响应、比较空间参数、把结果导出。处理是可选的，不是播放的前提。

## 2. 耳机空间音频

Jacket 面向普通双声道录音。它利用录音已有的左右声道线索进行双耳空间增强，不是 Dolby Atmos 解码器，也不能从立体声唯一还原录音现场。

| 模式 | 怎么工作 |
| --- | --- |
| **虚拟双音箱** | 把左右声道分别交给两个虚拟声源。可关房间作为干声参考，也可加入房间处理。 |
| **M/S 三路** | 把 Mid 放在正前、Side 放在两侧，并按频段调节侧声能量。 |
| **自适应空间增强（P/A）** | 分离主声与环境，可选经典 PCA、稳健 Wiener、协方差 v1、Wiener P2、APES；环境可送往四声道环境床、四向扩散或独立侧后点源。 |
| **独立 Crossfeed** | 用低通和延迟交叉混入减弱左右完全隔离，不经过 HRTF。 |

- **L/C/R 相干中置**可把识别为居中的成分送往独立中置，用于对比人声结像；不等于自动把原录音里偏置的声源拉回正中。
- **房间**有两条路径：轻量的 Apple Reverb，以及由分频镜像早反射和 Jacket 八向 FDN 晚场组成的可调房间。RT60 和阻尼属于 Jacket 晚场，不是 Apple 工厂混响的控制项。
- **双耳渲染**以 Apple **HRTF HQ** 为主，支持自定义 HRIR/BRIR 参考数据和兼容设备或摄像头头动追踪。PHASE 是可选的本地实时实验后端；需要可复现的离线 WAV 时，请明确选择 HRTF HQ。导出是固定头位的重新渲染，不是实时播放录音。
- **空间探针**可以对比方向、结像、房间和链路参数。指标来自数字域测试，不是个人耳机或真实房间的测量。

## 3. 音频 DSP 与播放

```mermaid
flowchart LR
    A["本地双声道 PCM"] --> B["可选 SRC / FIR 升频"]
    B --> C["可选空间处理：分配 / 房间 / 双耳渲染"]
    C --> D["可选后级限幅"]
    D --> E["Core Audio 输出"]
```

上图是正式版常用 HRTF 播放路径的概览；整曲静态余量与输出级限幅不在同一位置，详见[设置与链路说明](Docs/DSP-Hierarchy-and-Studio.md)。

- **分源家族升频**：常见的 2× 是 44.1 → 88.2 kHz 和 48 → 96 kHz；两族使用各自的 Halfband 规格。可选自定义 FIR、Apple 转换器与设备相关策略。应用展示滤波器频响与脉冲响应；详见 [SRC 说明](Docs/SRC.md)。
- **数值精度**：主要自写 DSP 内核使用 Float64 运算，音频总线和 Apple 渲染接口使用 Float32；这里不承诺端到端 bit-perfect。
- **原生播放**：本地曲库、专辑与艺术家视图、歌词，以及 Core Audio 设备选择和可选 Hog Mode。另有[外部实时输入](Docs/ExternalInput.md)，它的处理链与整曲离线导出不同。
- **八个精选预设**：EXT（外部化）、FID（保真）、CTR（中心结像），再加影院 CIN-1 和宽场 OUT-1。第一次可以用 FID-1 与 EXT-1 作对照，再去[预设说明](Resources/Presets/README.md)看完整参数。

## 4. 安装与从源码构建

1. 下载 [0.18.0 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.18.0/Jacket-0.18.0.dmg)，打开后把 `Jacket.app` 拖入「应用程序」。
2. 从旧版或 Preview 升级时，**先导出自建预设并备份 Jacket 本地数据**，再按[正式版发布说明](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0)全新安装。旧配置不保证兼容；不要把清理本地状态当成默认的覆盖更新。
3. 安装包采用 ad-hoc 签名，未公证。可从同一发布页下载校验文件，与 DMG 放在一起运行 `shasum -a 256 -c Jacket-0.18.0.dmg.sha256`。

> **输出电平**：精选预设默认关闭整曲峰值余量、响度归一和后级限幅。没有确认数字余量时，先在「输出与电平」开启适用的保护。下游模拟音量不能避免已经发生的数字削波。

在 Apple Silicon Mac 上安装 Xcode / Swift 工具链后，可运行：

```bash
zsh Scripts/package.sh --dmg
```

该脚本运行打包检查，并把产物写入 `dist/`。具体测试范围见[验证说明](Docs/Validation.md)和[本版验证报告](Docs/Report-kimi.md)。

## 5. 文档、贡献与许可

[设置与 DSP 链路](Docs/DSP-Hierarchy-and-Studio.md) · [空间探针](Docs/Spatial-Probe.md) · [试听指南](Docs/Listening.md) · [自定义 HRIR / SOFA](Docs/SOFA-HRIR-Reference.md) · [隐私](PRIVACY.md)

欢迎在 [Issues](https://github.com/MAXYXAM12/Jacket/issues) 提供可复现的反馈。提交代码前请阅读[贡献指南](CONTRIBUTING.md)；安全问题请按[安全政策](SECURITY.md)报告。源码采用 [GPL-3.0-or-later](LICENSE)，第三方声明见 [NOTICE](NOTICE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
