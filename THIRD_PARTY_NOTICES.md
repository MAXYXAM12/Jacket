# 第三方来源与声明

本文件区分 Jacket 仓库内的代码承继、运行时另行获取的外部工具，以及算法和界面设计参考。外部项目的名称、商标与服务仍归各自权利人所有。

## FIR 参考：RLPlayer-Mac

- 项目：[BH2VOQ/RLPlayer-Mac](https://github.com/BH2VOQ/RLPlayer-Mac)
- 许可证：GPL-3.0-or-later
- 上游 DSP 文件署名：rainlain（`okhuoyanyan`）与 BH2VOQ，2026

Jacket 的开发记录明确记载，早期 FIR 按 RLPlayer 的 Gaussian／Blackman-Harris 家族参数实现。当前代码仍包含相关家族名称、参数选择和 apodizing 设计承继。Jacket 使用 Swift 公式实时生成系数，本仓库不包含 RLPlayer 的 C++ 源文件或预生成系数表。

为避免削弱上游权利，Jacket 整体同样以 GPL-3.0-or-later 发布，并在 `NOTICE` 和相关源文件中保留上游署名。这里不声称 FIR 部分完全没有参考或承继 RLPlayer。

## 空间音频与摄像头追踪

Jacket 合并了作者此前本地 HeadTrackSpatial／HeadTrackSpatialApp 工程中的空间渲染与摄像头追踪实现，并进行了扩展。本地工程没有附带第三方许可证或外部作者署名。

发布前对具有辨识度的变量组合和公式进行了 GitHub 公开代码检索，未发现完全匹配来源。这是一项来源筛查，不是对全球代码或绝对原创性的法律保证。

## 运行时外部组件（不随本仓库分发）

### wrapper

- 源码项目：[itouakirai/wrapper](https://github.com/itouakirai/wrapper)
- 已核对的源码分支：`lite`
- 许可证：MIT
- 版权行：Copyright (c) 2026 WorldObservationLog

Jacket 当前默认拉取的镜像引用为 `ghcr-pull.ygxz.in/itouakirai/wrapper:arm`。容器镜像与源码仓库不是同一交付物；该引用可以由用户修改，当前没有固定镜像摘要。镜像内实际组件及其许可证应由镜像提供方另行确认。

### apple-music-downloader

- 项目：[zhaarey/apple-music-downloader](https://github.com/zhaarey/apple-music-downloader)
- 获取方式：用户启用相关功能时，由 Jacket 从上游默认分支浅克隆并构建
- 分发边界：本仓库不包含其源码或编译产物

在 2026-12-17 的发布核对中，上游默认分支未发现可用的 `LICENSE` 文件，GitHub 许可证接口也未返回许可证。不能把“公开可见”当作“已获开源授权”；未经权利人许可，不要把它的源码或二进制重新打包进 Jacket 的发布物。其运行与使用由用户根据上游条款自行决定。

### 其他外部工具

以下工具由用户系统或 Homebrew 提供，不包含在 Jacket 仓库中：

- [Apple container](https://github.com/apple/container)
- [Go](https://go.dev/)
- [GPAC](https://gpac.io/)
- [FFmpeg](https://ffmpeg.org/)（部分外部工具链可能使用）
- [Homebrew](https://brew.sh/)

这些项目分别适用自己的许可证。若未来把其中任何二进制、库、字体或资源加入 Jacket 发布物，必须重新审核并附带对应许可证与通知。

## Apple 平台框架

Jacket 调用 macOS 提供的 AVFAudio、AVFoundation、Vision、Core Audio、Core Media、CoreMotion、ScreenCaptureKit、WebKit、Accelerate、Security 和 SwiftUI 等系统框架。系统框架不随本仓库分发，使用受 Apple 平台许可约束。

“Apple HRTF”描述的是系统渲染能力，不表示 Jacket 使用或再分发了 Apple 的私有模型文件，也不表示 Apple 对 Jacket 提供背书。

## 算法、标准与论文参考

以下条目属于算法或标准参考，不表示复制了对应项目的代码：

- One-Euro Filter：Casiez、Roussel、Vogel，2012，用于降低姿态抖动并兼顾快速运动响应。
- RBJ Audio-EQ Cookbook：双二阶滤波器公式参考。
- ITU-R BS.1770-4：响度与 K 加权测量参考。
- Kaiser、Gaussian、Blackman-Harris、Parks–McClellan／Equiripple、Halfband 与多相重采样：公开数字信号处理方法和公式。

## 名称与界面参考

开发过程中参考过 Apple Music、HQPlayer 和 Roon 的功能命名或界面布局。Jacket 仓库不包含这些产品的私有代码、字体、音乐或专辑封面。相似的功能名称不表示代码来源、兼容承诺或官方关系。

Jacket 0.11.0 的图标采用 AI 辅助设计，母版为 `Resources/Icon.png`，可用 `zsh Scripts/render-icon.sh` 重新生成各尺寸图标。Jacket 与上述产品及其公司没有隶属或官方背书关系。
