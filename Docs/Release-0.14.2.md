Apple Silicon · macOS 14.2+ · Build 69

## 新增：导出空间音频 WAV

先在「空间音频」选好模式并应用设置，再在本地曲库或专辑里右键单曲，选择 **导出空间音频 WAV…**。选择保存位置后，Jacket 会重新解码并离线渲染整首曲目，不需要开始播放，也不占用输出设备。导出时可以取消，取消或出错不会用未完成文件覆盖已有 WAV。

- 输出为双耳／立体声 **32-bit Float WAV**。使用导出开始时的已应用设置，包括 P/A、房间、HRTF、升频、静态余量和响度设置，不写入播放音量、系统音量或设备 DSP。采样率不受当前 DAC 支持范围限制。
- 固定正前方；已启用的手动偏航保留。不录制摄像头或 AirPods 头动。PHASE 不支持离线导出，请显式切到 HRTF HQ 或 Auto。独立 Crossfeed 不经过 HRTF。
- Apple 渲染和自定义 HRIR／BRIR 均可导出，后者沿用同采样率、固定姿态、干声双音箱等限制。启用人工房间时会留出最多 8 秒供混响衰减。分块播放模式导出时改为整曲准备，因此不保证与实时播放逐样本相同。
- 首版仅支持本地文件，不支持 Apple Music 串流、进程 Tap、BlackHole、批量导出或 FLAC。较长曲目受内存和采样率限制。浮点 WAV 保留超过 0 dBFS 的样本；转换整数格式前建议留出余量。

发布前在 Apple Silicon CI 验证了实际 WAV 帧数、Crossfeed 串入、P/A 非静音输出、PHASE 拒绝及取消时保护原文件。未做实体设备听评。临时签名，未经 Apple 公证。

## English summary

Right-click a local track and choose **导出空间音频 WAV…** to export a stereo 32-bit float WAV. Export snapshots your applied DSP settings, renders offline at a fixed listening pose, and excludes playback and system volume. PHASE, live inputs, streaming media and batch export are not supported. A cancelled export leaves any existing file intact. Ad-hoc signed, not notarized.
