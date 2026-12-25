<p align="center">
  <img src="Resources/AppIcon.iconset/icon_256x256.png" width="100" alt="Jacket app icon">
</p>

<h1 align="center">Jacket</h1>

<p align="center"><strong>为 Mac 耳机听音而设计的原生 Hi-Fi 音乐播放器与开放式音频 DSP 实验平台</strong></p>

<p align="center">
  简体中文 · <a href="README.en.md">English</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/releases">Releases</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/issues">Issues</a>
</p>

**已发布版本 0.11.0 · build 50**　Apple Silicon · macOS 14.2+

[下载 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.11.0/Jacket-0.11.0.dmg) · [发布说明与 SHA-256](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.11.0) · [试听指南](Docs/Listening.md) · [升频与性能实测](Docs/Performance.md)

## 0.11.0 更新

新图标把金色 3.5 mm 插头和两侧的浅蓝声波放在磨砂玻璃底板上。Dock、侧栏和「关于」共用同一套图标。

- **浏览专辑**　封面顶部对齐，艺术家紧跟专辑名。曲目数和总时长保留在详情页。侧栏「设置」与其他导航项样式统一，「添加音乐」按钮更紧凑。
- **转到艺术家**　将指针移到专辑卡片、专辑标题下方或曲目行的艺术家姓名上，出现下划线和手形指针后即可点击。按 Esc 或点击返回箭头回到上一页。
- **查看输出**　左下角显示本地播放的独占状态、设备采样率、设备名、音源规格和处理模式。设备和引擎采样率不一致时会显示提示。悬停可查看渲染信息与准备耗时。

## 0.10.1 更新

按 **⌘O** 或把本地音乐从访达拖入窗口，可一次添加多个文件及文件夹。在“文件夹 → 管理来源”中查看、搜索和移除来源。文件夹每分钟自动更新，单独加入的曲目保持独立索引。离线或未能完整扫描的目录保留原索引。移除最后一个来源会清除相应曲目的收藏及播放记录，磁盘文件不变。

**设置 → 升频** 可为当前输出设备单独开启“优先使用 96 kHz”。默认沿用同族策略。新增 Apodizing 线性相位滤波器、输出流时钟核对及[处理顺序测试](Docs/SRC.md)。

侧栏只保留一个“设置”入口。“关于”显示安装版本和构建号，点击“检查软件更新”后才会访问 GitHub 查询最新正式版。加载进度显示在波形下方。播放键可切换就绪后自动播放或暂停。

**摄像头追踪** 使用鼻部相对双眼的位置估计偏航，Vision 角度作为备用。重新校准时也会重置侧倾基准。启用追踪后，面向屏幕校准一次，建议先关闭位移。

**自适应空间增强** 默认开启“稳定中央声像”，让接近居中的同相成分更多留在前方。四向扩散在同一角度的左右声源上使用匹配延迟。可在“空间音频 → 分解”中关掉保护进行对照。详见[声像与头动试听方法](Docs/Listening.md)。

## 从 MacBook 耳机口出发

Jacket 的名字来自 **MacBook headphone jack**。戴上耳机播放普通双声道录音时，你可以保留原来的左右声道，也可以把声音放到面前的一对虚拟音箱上，或者尝试把录音中的环境感送向两侧和后方。每一步处理都可以单独比较。

Jacket 支持本地曲库、专辑与艺术家浏览、播放队列、歌词和聆听统计。你可以选择内置耳机口或外接 DAC，查看引擎与设备采样率、输出格式以及独占状态。系统和设备决定可用的输出格式，独占模式本身不能证明逐位透明。

## 从哪里开始

1. 打开 DMG，将 **Jacket.app** 拖入“应用程序”。本版为 arm64 临时签名，未进行 Developer ID 签名及 Apple 公证。更新时沿用现有曲库和偏好设置。
2. 导入本地音乐，在「输出与性能」确认设备、音量和采样率。选择设备或启动播放可能改变系统默认输出。第一次比较时可先关闭空间处理，听熟原始立体声。
3. 想模拟桌面音箱，选择「空间音频 → 虚拟双音箱」，先关房间和头动。想保留前方结像、增加环境包围感，选择「自适应空间增强 → 方案」，从「基础分解」开始。
4. 一次改变一个选项，点击「应用更改」。观察「输出与性能」里的首批就绪和整曲完成时间。前者不含实际设备出声延迟。

## 信号架构

下图按功能展示本地音频的可选路径。虚拟音箱决定声音在哪里，P/A 估计声音成分，M/S 控制左右共同信号与差异信号，双耳渲染把声场映射到耳机。

```mermaid
flowchart TD
    A["本地文件"] --> B["解码与可选升频"]
    A -.-> C["Apple 乐器活动分析"]
    B --> D{"播放模式"}
    D --> E["立体声或 Crossfeed"]
    D --> F["虚拟音箱、M/S 三路或环境床"]
    D --> G["自适应 P/A 分解"]
    G --> H["可选 NMF 与 WPE 精修"]
    H --> I["M/S 环境发送"]
    C -.-> I
    I --> J["前方声源与环境布局"]
    J --> K["可选房间与反射"]
    F --> K
    K --> L["Apple 双耳渲染"]
    T["Vision 或耳机姿态"] -.-> L
    L --> O["耳机输出"]
    E --> O
```

### 五种空间处理模式

| 模式 | 信号处理 | 适合比较 |
|---|---|---|
| 独立 Crossfeed | 将低通、延迟后的对侧声道少量混入，不经过 HRTF | 左右极端分离的录音 |
| 虚拟双音箱 | 将 L/R 放到前方两个声源上，可调夹角、距离和高度 | 音箱几何与房间效果 |
| M/S 三路 | 中央信号放在正前方，差异信号送向两侧 | 分频宽度、低频收拢和人声位置 |
| 立体声环境床 | 将整段立体声作为环境床渲染 | 整体方位与头动 |
| 自适应空间增强 | 估计 Primary 和 Ambient，前方保留未发送的成分 | 前方清晰度与侧后方包围感 |

自适应模式可在协方差模型、稳健 Wiener 和经典 PCA 之间选择。协方差模型支持 NMF 频谱先验和 WPE 延迟预测精修。环境输出可选双声道床、独立侧后声源、四声道床或四向扩散。发送前后可检查信号互补性，但两声道录音无法唯一确定录音现场的声源和房间。Jacket 不解码 Dolby Atmos 对象。

房间处理按模式提供早期反射、晚混响、Apple Reverb 或镜像声源。Apple Auto、HRTF HQ 使用 AVAudioEnvironmentNode。PHASE 可用于虚拟双音箱和自适应模式，使用系统默认输出与整曲调度。头动可选摄像头 Vision 或兼容耳机的 Core Motion，取决于设备和权限。临时签名版本未启用需专用授权的个性化空间音频或系统自动头部姿态。

### 流式分块分析（实验，默认关闭）

在「空间音频 → 自适应空间增强 → 分解」选择协方差模型，分解强度大于零，使用 Auto 或 HRTF HQ。整曲静态余量和响度归一化都关闭时，可打开「流式分块分析（实验）」并应用。若需要这些电平策略，请保留整曲分析。

| 策略 | 什么时候可以开始播放 | 取舍 |
|---|---|---|
| 全局分析 | 先解码并学习整曲统计，支持按批交付已精修片段 | 适合固定参数反复比较，启用乐器辅助时等待曲线 |
| 流式分块分析 | 首批重叠窗口处理完即可起播，其余区间在后台完成 | 局部统计会影响分解，迟到的乐器引导只作用于尚未交付的部分 |

这是本地文件的处理开关。为了支持回放和拖动，两种路径仍保留整曲 PCM，内存占用会随时长增加。拖到尚未完成的区间需要等待。

Apple Music Understanding 在支持此框架的 macOS 27 及相应构建上可用。它在独立进程中估计人声、鼓和贝斯的活动曲线，用来调整环境发送量。它不输出独立乐器音轨。分析失败时继续使用纯 DSP，进程内最多缓存 12 首曲目的成功分析结果。

## 升频与电平

在 **设置 → 升频 → 本地升频转换器** 中选择处理方式。设置适用于本地立体声和空间播放，在下次载入时生效。要从当前位置试听，点击“将升频设置应用到当前曲目”。44.1 和 48 kHz 音源可按设备能力升至 2× 或 4×，采样率相同时直接跳过转换。

| 转换器 | 适用场景 |
|---|---|
| Jacket FIR | 自定义通带和阻带，查看实际脉冲、前后振铃与群延迟 |
| Apple Mastering · Max | 优先保留接近原始奈奎斯特频率的成分 |
| Apple Mastering · High | 采用同一算法的 High 质量档，过渡带稍宽，低电平振铃较短 |
| Apple Normal · Max | 振铃较短，44.1 kHz 音源的高频衰减较早 |
| Apple Minimum Phase · Max | 减少主峰前振铃，接受较长的后振铃与随频率变化的群延迟 |

**Jacket FIR** 默认使用 Kaiser 18 kHz 线性相位。想保留 20 kHz 带宽，可将通带边缘设为 20 kHz。Equiripple 用加权最小二乘法控制通带与阻带误差，Gaussian 采用高斯窗，Halfband 保留原样本并只计算中间点。Halfband 的过渡带跨越原奈奎斯特频率。线性与三次插值仅供比较。

Kaiser、Gaussian 和 Apodizing 在线性相位下支持 4×。Equiripple、Halfband、混合与最小相位限 2×，Halfband 固定为线性相位。前后振铃时长、阶跃过冲和镜像抑制的取舍见[升频实测与复测方法](Docs/SRC.md)。

**电平** 提供波形、响度和峰值估计、静态增益控制及可选的输出限幅。渲染前的估计无法保证最终双耳真峰值上限。

以下时间来自 v0.10.0。在 M4 Pro 上，三分钟合成样本开启精修及乐器辅助后，原采样率下的首批就绪时间从全局分析的 6.97 秒降至流式的 0.91 秒。开启 Jacket 2× 和 Apple 2× 时流式首批分别为 1.85 和 2.06 秒。详见 [测试方法和完整数据](Docs/Performance.md)。

## 构建与验证

使用 Apple Silicon Mac 和 Swift 工具链。发行包在 macOS 27 SDK 环境构建。仅支持较旧 SDK 的构建可能缺少乐器分析。

```zsh
zsh Scripts/package.sh --dmg
zsh Scripts/bench.sh
```

第一条命令构建主程序与独立分析助手，执行离线回归、签名和镜像校验，输出到 `dist/`。第二条运行离线基准。无参数运行 JacketChecks 或使用硬件诊断可能改变输出设备、采样率及设备音量。请在适合硬件测试的环境中单独运行。

## 权限、隐私和外部组件

Jacket 按所使用的功能请求文件与音乐库访问、摄像头、运动数据和系统音频采集权限。摄像头画面与捕获的原始音频在本机内存中处理，不由 Jacket 保存或上传；更多说明见 [PRIVACY.md](PRIVACY.md)。

### Apple Music 外部下载环境

本地播放和核心 DSP 不需要以下工具。可选 Apple Music 下载功能会另行安装或调用 Homebrew、Go、GPAC、Apple `container`、wrapper 和 apple-music-downloader；这些外部组件**不包含在本仓库中**。

当前实现存在以下安全边界：

- apple-music-downloader 使用上游默认分支，未固定提交；
- wrapper 镜像引用可配置，默认引用未固定镜像摘要；
- 为兼容登录与会话文件布局，用户主目录会挂载进容器；
- 用户可选择将 Apple ID 密码保存至 macOS 钥匙串，双重认证码通过权限为 `0600` 的临时文件传递。

因此该功能不应被视为与主机完全隔离。使用前请审阅上游源码与镜像来源，并参阅 [SECURITY.md](SECURITY.md) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 贡献与许可证

欢迎通过 [Issues](https://github.com/MAXYXAM12/Jacket/issues) 提供问题反馈、可复现的 DSP 测试、文档及代码改进。提交贡献前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)（含 DCO 签署要求）；安全问题请按 [SECURITY.md](SECURITY.md) 私密报告。

- Copyright © 2026 MAXYXAM12.
- Jacket 采用 [GNU General Public License v3.0 or later](LICENSE)（`GPL-3.0-or-later`）。许可证不转移作者的版权；对外分发的衍生作品须遵守相应源码、许可证及声明要求。
- Jacket 早期的 Gaussian、Blackman–Harris 滤波器参数和 apodizing 滚降设计参考了 [RLPlayer-Mac](https://github.com/BH2VOQ/RLPlayer-Mac)。Jacket 在本地计算 FIR 系数，Apple 转换器由 AVAudioConverter 提供。具体来源及署名见 [NOTICE](NOTICE) 和 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
- Jacket 名称及图标的使用见 [TRADEMARK.md](TRADEMARK.md)。Jacket 与 Apple、HQPlayer、Roon 或 RLPlayer 无隶属或官方背书关系。
