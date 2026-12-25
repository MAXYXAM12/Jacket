<p align="center">
  <img src="Resources/AppIcon.iconset/icon_256x256.png" width="100" alt="Jacket">
</p>

<h1 align="center">Jacket</h1>

<p align="center">为耳机聆听设计的原生 macOS 音乐播放器</p>

<p align="center">
  简体中文 · <a href="README.en.md">English</a> ·
  <a href="https://github.com/MAXYXAM12/Jacket/releases/latest">下载 DMG</a> ·
  <a href="Docs/Listening.md">试听指南</a>
</p>

Jacket 的名字来自 **MacBook headphone jack**。用耳机听同一段双声道录音，你可以保留原有的左右声道，模拟面前的一对音箱，或让人声留在前方、环境声延伸到两侧和身后。

Jacket 支持 Mac 内置耳机口和外接 DAC。你可以按专辑、艺术家或文件夹浏览本地音乐，管理播放队列和收藏，查看歌词与聆听统计。

## 开始使用

需要搭载 Apple 芯片的 Mac，运行 macOS 14.2 或更高版本。安装包采用临时签名，未经 Apple 公证。

1. 从[下载页](https://github.com/MAXYXAM12/Jacket/releases/latest)获取 DMG，打开后将 **Jacket.app** 拖入「应用程序」。
2. 按 **⌘O** 或从访达拖入音乐文件和文件夹。在「文件夹 → 管理来源」中管理曲库路径。
3. 打开「设置 → 输出与性能」，确认设备和音量。选择设备或开始播放可能改变系统默认输出。

## 空间音频

第一次试听时，先关闭空间音频，选一段熟悉的人声。再进入「设置 → 空间音频」，选择「虚拟双音箱」，保持房间和头动追踪关闭，点击「应用更改」。比较人声的位置，再逐项打开其他效果。

| 模式 | 适合怎样听 |
| --- | --- |
| 独立 Crossfeed | 将少量经过低通和延迟的对侧信号混入，缓和乐器完全偏在一侧的听感。 |
| 虚拟双音箱 | 在前方放置左右音箱，调整夹角、距离和高度，模拟桌面听音。 |
| M/S 三路 | 把左右声道的共同成分放在中央，差异成分分送两侧，按频段调整宽度。 |
| 立体声环境床 | 将整段立体声作为一个声场渲染，感受转头时声场方位的变化。 |
| 自适应空间增强 | 估计前景声与环境声，调整送往侧后方的环境声比例，兼顾前方定位与包围感。 |

**自适应分解**（P/A）从双声道混音中估计两类成分，无法唯一还原原始分轨或录音现场。可分别独听前景声和环境声，检查人声或鼓点是否被送到了侧后方。实验性的流式分块分析可缩短起播等待，仍会缓存整曲音频。

**双耳渲染**将虚拟声源转换为左右耳听到的声音。可选 Apple Auto 或 HRTF HQ。虚拟双音箱和自适应模式还支持 PHASE，使用系统默认输出。

**头动追踪**可使用摄像头或兼容耳机的运动传感器。使用摄像头时，先正对屏幕校准，再缓慢转头，听前方声源能否稳定在原位。

### 本地播放信号路径

```mermaid
flowchart TD
    A["解码与可选升频"] --> B{"播放模式"}
    B --> C["立体声或独立 Crossfeed"]
    B --> D["虚拟双音箱、M/S 三路或环境床"]
    B --> E["自适应 P/A 分解"]
    E --> F["M/S 分配与声源布局"]
    F --> G["可选房间效果"]
    D --> G
    G --> H["双耳渲染"]
    I["头部姿态"] -.-> H
    H --> J["耳机输出"]
    C --> J
```

## 升频与输出

在「设置 → 升频」选择 Jacket FIR 或系统采样率转换器。以 44.1 kHz 和 48 kHz 音源为例，2× 升频分别输出 88.2 kHz 和 96 kHz。可用倍率取决于滤波器和输出设备。

Jacket FIR 可调整通带、阻带衰减和相位，并查看脉冲响应与振铃。播放时，左下角会分别显示音源规格和设备采样率，方便核对实际输出。

[滤波器与升频实测](Docs/SRC.md) · [起播性能](Docs/Performance.md) · [P/A 分解原理](Docs/PrimaryAmbientModel.md)

## 权限与隐私

摄像头画面和采集的系统音频仅在本机内存中处理，Jacket 不保存或上传原始数据。可选的在线音乐下载环境会挂载用户主目录，部分外部组件未锁定版本。启用前请阅读[隐私说明](PRIVACY.md)和[安全说明](SECURITY.md)。

## 从源码构建

在装有 Swift 工具链的 Apple Silicon Mac 上，从仓库根目录运行以下命令。脚本会构建应用、运行离线检查，并将校验后的安装包写入 `dist/`。

```zsh
zsh Scripts/package.sh --dmg
```

[反馈问题](https://github.com/MAXYXAM12/Jacket/issues) · [贡献指南](CONTRIBUTING.md) · [GPL-3.0-or-later](LICENSE) · [名称与图标](TRADEMARK.md)
