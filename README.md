# Jacket

Jacket 是一款面向 Apple Silicon Mac 的原生音乐播放器，重点提供可定制的 2 倍升频 FIR 滤波、头动追踪空间音频，以及本地音乐库和 Apple Music 相关功能。

当前源码版本：**0.9.6 Demo（build 41）**。

## 主要功能

- **可定制的 2 倍升频**：Kaiser、Gaussian、Blackman-Harris、Halfband 与 Equiripple 设计，支持线性、最小和混合相位选项。
- **实际系数验证**：显示通带偏差、阻带响应、群延迟和脉冲响应；流式渲染与整曲参考渲染设有数值一致性检查。
- **空间音频**：基于 `AVAudioEnvironmentNode` 的 Apple HRTF 渲染，支持四段侧声道 M/S、双声道直放、独立 Crossfeed、Monitor/Room 虚拟音箱和环境床布局；包含独立早期反射、Late RT60 与瞬态保护。
- **头动追踪**：可使用前置摄像头的 Vision 人脸姿态，或兼容头戴耳机的运动数据；包含校准、灵敏度与平滑设置。
- **音频输出**：Core Audio 输出设备管理、可选 Hog Mode、物理格式检测、硬件音量与响度分析。
- **音乐库与歌词**：本地曲库、专辑与艺术家视图、收藏、播放统计和歌词显示。
- **Apple Music 功能**：网页会话、系统音频采集，以及由外部 wrapper／downloader 提供的可选下载环境。

## 系统要求

- Apple Silicon（arm64）Mac
- macOS 14.2 或更高版本
- 支持 macOS 26 SDK 的 Swift/Xcode Command Line Tools（项目清单的 tools-version 为 5.9）

仅构建核心程序不需要第三方 Swift Package。部分 Apple Music 功能会另行使用 Homebrew、Go、GPAC、Apple `container`、wrapper 和 apple-music-downloader；这些外部组件**不包含在本仓库中**。

## 从源码运行

```bash
git clone https://github.com/MAXYXAM12/Jacket.git
cd Jacket
swift build
zsh Scripts/run.sh
```

## 构建 App 和 DMG

```bash
zsh Scripts/package.sh
```

输出位于：

- `dist/Jacket.app`
- `dist/Jacket-0.9.6-Demo.dmg`

打包脚本当前仅进行 **ad-hoc 签名**，不进行 Apple Developer ID 签名或公证。首次打开时，macOS 可能要求你在“隐私与安全性”中确认。许可证和第三方声明会复制到 App 的 `Contents/Resources`。

## 空间音频 P0/P1（0.9.6 Demo）

本版本新增 Monitor、独立 Crossfeed、自适应 Primary–Ambient 空间增强（实验），以及独立空间 DSP 参考实现。开发状态、算法边界与后续工程验收见 [Spatial Roadmap](Docs/SpatialRoadmap.md)。默认仍使用 Apple HRTF；实验模式不是对原始三维声场的唯一恢复。

## 检查

```bash
swift run JacketChecks
```

不接触系统 HRTF、真实输出设备或硬件音量的纯 DSP 检查：

```bash
swift run JacketChecks --spatial-dsp
swift run JacketChecks --dsp-only
```

默认检查覆盖 FIR 数值、流式渲染、音频链路、空间处理、输出设备检测及硬件音量等 15 项。检查会暂时写入输出设备音量并尝试获取／释放 Hog Mode，音量随后恢复，设备采样率可能按测试链路调整；运行前请确保这不会干扰你正在进行的音频工作。

以下诊断会使用真实音频硬件，不应在普通 CI 中自动运行：

```bash
swift run JacketChecks --spatial-live
swift run JacketChecks --output
```

Apple Music 环境准备、登录和停止属于有外部副作用的诊断操作，不属于默认检查。

## 权限

Jacket 会按功能请求以下权限：

- **摄像头**：在本机计算头部朝向，用于空间音频；不保存或上传摄像头画面。
- **运动数据**：读取兼容耳机的头部运动数据。
- **系统音频采集**：把 Apple Music 网页播放音频接入 Jacket 的处理链路；原始音频只在本机内存中处理。
- **文件与音乐库访问**：读取你选择的音频文件及元数据。

详见 [PRIVACY.md](PRIVACY.md)。

## 外部组件与安全边界

Apple Music 下载环境是可选功能。首次准备时，Jacket 会安装或调用外部工具、获取上游源码，并拉取容器镜像。当前实现：

- 从上游默认分支获取 apple-music-downloader，未固定提交；
- 使用可配置的 wrapper 镜像引用，默认引用未固定摘要；
- 为兼容 wrapper 的登录与会话文件布局，把用户主目录挂载进容器；
- 可选择把 Apple ID 密码保存在 macOS 钥匙串中，双重认证码通过权限为 `0600` 的临时文件传递。

因此，这些功能不应被视为与主机完全隔离。使用前请审阅上游项目和镜像来源，并阅读 [SECURITY.md](SECURITY.md) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 许可证与权益

Copyright © 2026 MAXYXAM12。

Jacket 采用 [GNU GPL v3 或更新版本](LICENSE)（`GPL-3.0-or-later`）。你仍保留自己代码的著作权；该许可证要求对外分发的衍生作品继续提供相应源码并保留许可证与修改声明，而不是放弃你的版权。

Jacket 的 FIR 开发参考了 GPL-3.0-or-later 许可的 RLPlayer-Mac。具体来源、外部组件及算法参考见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

Jacket 名称和图标的项目标识使用见 [TRADEMARK.md](TRADEMARK.md)。Jacket 与 Apple、HQPlayer、Roon 或 RLPlayer 没有隶属或官方背书关系。

## 参与贡献

欢迎提交问题、数值验证、文档与代码改进。贡献流程和 DCO 签署要求见 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请优先按 [SECURITY.md](SECURITY.md) 私密报告。
