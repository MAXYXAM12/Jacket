Apple Silicon · macOS 14.2+ · Build 68

## 相比 0.14.0 改了什么

- **播放与设备切换**：准备中的曲目切换输出时，会按新设备重算目标采样率，不再继续使用旧设备的准备结果。曲库扫描不会把暂时离线的独立文件当成已删除。音量滑块仍保留玻璃样式，拖动期间的系统音量变化不再被统一忽略。
- **P/A 分块播放**：满足分块播放条件时，首个完整分析窗即可交付，其后的重叠区仍留待下一窗。两分钟以上的曲目使用本机匿名临时文件暂存 PCM；整曲响度归一化和静态峰值保护仍走原有整曲路径。该改动不是固定内存上限，也不意味着可立即跳到尚未分析的位置。
- **房间与头动**：房间衰减预览区分模型设定、混响网络实测和双耳渲染测量；数据不足的频带不会强行给出衰减时间。本地摄像头或传感器姿态长时间未更新时会回正，原有方向校准保留；Apple 系统管理的头动不受此逻辑影响。
- **外部输入**：休眠或撤销 BlackHole 输入所需的麦克风权限时停止采集，唤醒不自动重新采集。仍使用指定进程 Tap 或 BlackHole；本版不安装名为 Jacket 的虚拟声卡。

## 默认关闭的实验功能

- **P/A 与晚场**：主声置信保护、四向环境发送的目标协方差保护，以及只作用于晚混响激励的中低频避让。建议逐项开启并等响对照。M0–M7 不变，另附 N6/N7 用于固定头位对照。试听预设会关闭归一化、峰值保护和限幅，导入前备份设置并先降低音量。
- **自定义双耳渲染**：可导入转换后的 SOFA HRIR、四通道实测 BRIR 或可选 HpTF 校正。仅支持采样率一致、固定头位、干声虚拟双音箱、关闭渲染后限幅的本地双声道曲目（最长 10 分钟）；不支持外部输入或自研实时头动。静态卷积只保留实数信号所需的频谱半边，减少频域乘加和频谱缓存。BRIR 不会叠加人工房间；条件不满足时使用原选渲染后端。未附带第三方测量数据。

[SOFA 导入与数据格式](https://github.com/MAXYXAM12/Jacket/blob/v0.14.1/Docs/SOFA-HRIR-Reference.md) · [试听预设与测量方法](https://github.com/MAXYXAM12/Jacket/blob/v0.14.1/Experiments/015b/README.md)

## 验证与安装

发布前在 Apple Silicon 的 macOS CI 上编译，运行原生 DSP、采样率、空间渲染、姿态与流式回归，并核对下载的 DMG SHA-256。未在实体耳机、USB DAC 或视频播放器上验证听感、实际延迟或长期 A/V 同步。0.15 / 0.16 路线中的全链路固定容量缓冲和实时自定义双耳跟踪尚未完成。

DMG 为临时签名，未经 Apple 公证。公开版沿用正式 Jacket 的应用标识与曲库路径；此前独立 Lab 的设置不会自动迁移。

## English summary

Output changes invalidate stale in-flight preparation. Windowed P/A can publish its first safe analysis window earlier; long tracks use private temporary PCM storage without claiming a fixed RSS limit. Room estimates distinguish modeled settings from measured decay. Stale local head poses recenter without deleting calibration. Live capture stops on sleep and does not restart automatically.

Optional experiments include P/A confidence protection, late-reverb masking control, and local static SOFA/BRIR playback with optional HpTF. No Jacket virtual audio device is installed. Ad-hoc signed, not notarized; physical playback and A/V sync were not verified.
