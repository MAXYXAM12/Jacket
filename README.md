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

**当前版本：0.9.7 Demo（build 42）** · Apple Silicon · macOS 14.2+

[下载 Jacket 0.9.7 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.9.7/Jacket-0.9.7-Demo.dmg) · [版本说明与 SHA-256 校验文件](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.9.7)

## 1. 关于 Jacket

Jacket 的名字来自 **MacBook headphone jack（MacBook 的 3.5 mm 耳机接口）**。它的出发点是利用 MacBook 自身的音频硬件和 Apple Silicon 的计算能力，探索一条兼顾日常音乐欣赏、数字信号处理实验和耳机空间听觉的播放链路。

Jacket 希望让听者不仅能播放音乐，还能理解、选择并验证播放过程中发生的处理：从采样率转换和滤波器设计，到音量与峰值管理，再到将普通双声道录音转换为适合耳机聆听的双耳空间表现。

项目的三个核心方向是：

| 方向 | 设计目标 |
| --- | --- |
| **数字音频处理** | 可配置的升频 FIR、明确的数值处理流程，以及可检查的实际滤波器响应 |
| **耳机空间音频** | 基于原有立体声信息、双耳渲染、房间声学和头动追踪的空间增强 |
| **原生音乐播放体验** | macOS 原生界面、本地音乐管理与 Core Audio 输出控制 |

Jacket 的目标不是默认强制对所有音乐进行处理。升频、空间增强和增益管理等功能可按需配置；用户可以在普通立体声播放与不同 DSP 方案之间进行比较。

## 2. 音频 DSP 与升频

### 2.1 采样率转换与数值链路

Jacket 的升频策略以保持源采样率家族为原则。常见升频为 **44.1 → 88.2 / 176.4 kHz** 和 **48 → 96 / 192 kHz**；其中 Halfband、Equiripple 和相位整形仅支持 2×，界面会限制实际倍率；其他采样率的曲目可保留原生采样率，不必一律转换为 96 kHz。

本地常规 DSP 链路以 Float64 进行分块处理和 FIR 累加，在峰值分析及可选静态增益之后转换为 Float32，交由 macOS 音频引擎输出。无需 DSP 且满足条件时，也提供直接 Float32 播放路径。Float64 是内部计算精度，并不代表 DAC 的实际解析度或整个系统具有 64 bit 的有效动态范围。

### 2.2 可定制 FIR 滤波器

Jacket 提供多相 sinc FIR、Halfband、参数化滤波器及固定预设，包括 Gaussian / Kaiser / Blackman–Harris 窗函数和 Parks–McClellan Equiripple 设计，并保留 apodizing 变体。在线性与三次插值等简短内核之间也可作对照实验。

用户可以根据所选算法调节：

- 通带边缘频率与过渡带；
- 目标阻带衰减与通带纹波；
- 滤波设计方法及线性、最小或混合相位（部分结构限定线性相位）。

**设计目标不等于实际性能。** Jacket 根据实际生成的滤波器系数展示频率响应、通带偏差、阻带响应、群延迟与脉冲响应，并通过分块与整曲参考结果的数值一致性测试检查实现。

### 2.3 动态范围与峰值分析

- Sample Peak、FIR 真峰值估计、RMS、LUFS、峰均比与波形分析。
- 可选的仅衰减响度归一化和基于峰值估计的静态增益调整，而不是默认插入动态压缩或限幅器。
- 空间处理后提供可选的静态余量管理。当前并非对动态 HRTF 最终双耳输出的严格真峰值限制。

## 3. 空间音频：Stereo-to-Binaural Enhancement

Jacket 的空间音频主要面向普通双声道 PCM 音乐与耳机：通过保留和重构立体声的空间线索，在不假定原始录音拥有独立声道对象的情况下，探索更自然的双耳表现。它不是 Dolby Atmos 解码器，也并不声称能够从立体声唯一恢复录音时的真实三维声场。

### 3.1 空间渲染模式

| 模式 | 工作方式 |
| --- | --- |
| **独立 Crossfeed** | 通过低通、分数延迟与交叉混入减弱耳机左右声道完全隔离，并补偿中央声像电平；不使用 HRTF 或额外房间处理。 |
| **虚拟双音箱** | L/R 映射为两个 HRTF 点声源；房间关闭为 Monitor，开启为 Room；不级联 Crossfeed。 |
| **M/S 三路** | 将立体声拆分为 Mid 与 Side 成分，映射至中间及两侧，并提供四频段 Side 增益控制。 |
| **立体声环境床** | 将原始立体声作为随头部姿态变化而渲染的环境床。 |
| **自适应空间增强（实验）** | 使用时频域 Primary–Ambient 分析估计主要成分和残余环境成分，分别经前方点声源与环境床渲染。 |

旧版自然音箱仅为已有配置保留；旧 Monitor 自动迁移为虚拟双音箱（房间关闭）。设置按模式显示相关参数，整曲预处理改为显式应用；几何及头动参数在无待应用编辑时可实时调节。新配置默认固定正前方，不自动开启摄像头。

### 3.2 可调空间线索与房间声学

- **M/S 频段控制：**可调低频单声道化、分频点、四段 Side 增益与高频柔化，以控制不同频段的宽度与声像。
- **虚拟声源几何：**可配置方位角、扬声器半径、距离、高度与声源增益等相关参数。
- **早期反射与晚混响：**房间预设、反射延时与电平、Late RT60、混响阻尼、频率塑形和瞬态保护。

当前主要的生产双耳渲染后端为 Apple 的 `AVAudioEnvironmentNode`。空间预处理仍包含整曲缓冲阶段，不应理解为全链路实时、自适应流式空间 DSP。

### 3.3 头动追踪

Jacket 可通过 Mac 前置摄像头的 Vision 人脸姿态估计，或兼容的 AirPods / 耳机运动传感器，动态更新听者方向；支持校准、灵敏度与姿态平滑设置。开启追踪后，虚拟声场可尝试随头部方向进行相对旋转。实际延迟和定位准确性仍待硬件验证。

### 3.4 研究与工程状态

0.9.7 Demo 还提供若干独立技术参考实现：分块 M/S 与房间处理、方向性 HRIR FIR 卷积、镜像声源、FDN 扩散混响以及 ITD、ILD、IACC、DRR 等双耳指标。部分尚未接入实际播放链，未内置测量型 HRIR 数据集或 SOFA 导入器。

完整的已实现范围、算法边界、数值验收和后续目标见 [Spatial Roadmap](Docs/SpatialRoadmap.md)。耳机 EQ、个性化 HRTF、多声道上混（P2/P3）不包含在 0.9.7 Demo 中。

## 4. 播放器与 macOS 集成

| 功能 | 特点 |
| --- | --- |
| **本地音乐库** | 曲目扫描、元数据与封面、专辑及艺术家视图、收藏、播放统计、歌词和播放模式 |
| **Core Audio 输出** | 输出设备管理、采样率与物理格式检查、可选 Hog Mode、硬件音量控制；以 MacBook 内置耳机输出为主要设计场景 |
| **Apple Music** | 网页会话、系统音频采集以接入 Jacket 音频处理链路，以及可选的外部下载环境 |
| **macOS 原生体验** | 使用 Swift / SwiftUI、AVFoundation / AVFAudio、Accelerate、Core Audio 以及 Vision / Core Motion 等系统技术 |

实际硬件输出格式、独占能力及采样率取决于设备和系统状态。Hog Mode 本身也不是 bit-perfect 的充分保证。

## 5. 安装与使用

### 系统要求

- Apple Silicon（arm64）Mac；不发布 Intel 版安装包。
- macOS 14.2 或更高版本（新系统的界面效果按系统版本使用）。
- 如需从源码构建，使用支持 macOS 26 SDK 的 Swift / Xcode Command Line Tools（Swift Package 清单为 tools-version 5.9）。

### 下载

1. 从 [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases) 下载 DMG。
2. 打开磁盘映像，将 `Jacket.app` 拖入“应用程序”。
3. 建议先测试普通本地音乐播放，再开启升频、空间音频及头动追踪等选项。

目前发布的是 **Demo / Pre-release**。App 采用 ad-hoc 签名，未经 Apple Developer ID 签名或公证；首次打开时 macOS 可能要求在“系统设置 → 隐私与安全性”中确认。可在 Release 页面获取 SHA-256 校验文件。

## 6. 从源码构建与验证

核心程序不依赖第三方 Swift Package。

```bash
git clone https://github.com/MAXYXAM12/Jacket.git
cd Jacket
swift build
zsh Scripts/run.sh
```

构建 App 和 DMG：

```bash
zsh Scripts/package.sh
```

输出位于 `dist/Jacket.app` 和 `dist/Jacket-0.9.7-Demo.dmg`。打包时会将许可证和第三方声明复制到 App 的 `Contents/Resources`。

### DSP 回归检查

无需访问系统 HRTF、真实输出设备或硬件音量的检查：

```bash
swift run JacketChecks --spatial-dsp
swift run JacketChecks --dsp-only
```

完整检查及硬件相关诊断：

```bash
swift run JacketChecks
swift run JacketChecks --spatial-live
swift run JacketChecks --output
```

完整检查还覆盖输出设备及硬件音量等功能，可能暂时写入设备音量、尝试获取/释放 Hog Mode，并按测试链路调整采样率。请仅在适合进行真实音频硬件测试的环境中运行，不要在普通 CI 中自动执行上述完整检查与硬件诊断。Apple Music 环境准备、登录与停止同样具有外部副作用。

**0.9.7 发布验证：**arm64 Release 构建、两组 DSP-only 回归、App 签名与 DMG 校验和已通过。实际 DMG 挂载、系统 HRTF、音频硬件、摄像头和运动传感器尚未完成真实环境验证。

## 7. 权限、隐私和外部组件

Jacket 按所使用的功能请求文件与音乐库访问、摄像头、运动数据和系统音频采集权限。摄像头画面与捕获的原始音频在本机内存中处理，不由 Jacket 保存或上传；更多说明见 [PRIVACY.md](PRIVACY.md)。

### Apple Music 外部下载环境

本地播放和核心 DSP 不需要以下工具。可选 Apple Music 下载功能会另行安装或调用 Homebrew、Go、GPAC、Apple `container`、wrapper 和 apple-music-downloader；这些外部组件**不包含在本仓库中**。

当前实现存在以下安全边界：

- apple-music-downloader 使用上游默认分支，未固定提交；
- wrapper 镜像引用可配置，默认引用未固定镜像摘要；
- 为兼容登录与会话文件布局，用户主目录会挂载进容器；
- 用户可选择将 Apple ID 密码保存至 macOS 钥匙串，双重认证码通过权限为 `0600` 的临时文件传递。

因此该功能不应被视为与主机完全隔离。使用前请审阅上游源码与镜像来源，并参阅 [SECURITY.md](SECURITY.md) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 8. 贡献与许可证

欢迎通过 [Issues](https://github.com/MAXYXAM12/Jacket/issues) 提供问题反馈、可复现的 DSP 测试、文档及代码改进。提交贡献前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)（含 DCO 签署要求）；安全问题请按 [SECURITY.md](SECURITY.md) 私密报告。

- Copyright © 2026 MAXYXAM12.
- Jacket 采用 [GNU General Public License v3.0 or later](LICENSE)（`GPL-3.0-or-later`）。许可证不转移作者的版权；对外分发的衍生作品须遵守相应源码、许可证及声明要求。
- FIR 开发参考了同样采用 GPL-3.0-or-later 的 RLPlayer-Mac。算法来源与第三方权利声明详见 [NOTICE](NOTICE) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- Jacket 名称及图标的使用见 [TRADEMARK.md](TRADEMARK.md)。Jacket 与 Apple、HQPlayer、Roon 或 RLPlayer 无隶属或官方背书关系。
