# Jacket 0.15.0 · Build 71

**请选择 Jacket-0.15.0-build71.dmg**。Build 71 进一步降低长曲内存占用，前方和环境独听切换改用短渐变，导出直通试听时停止头追。原版 Jacket-0.15.0.dmg 及 v0.15.0 标签对应 Build 70，继续保留。两版共享同一份预设包。

Apple Silicon · macOS 14.2 及以上 · 临时签名，未经 Apple 公证

- **导出与复听**　修正补尾改变原曲 P/A 结果、固定头位改变渲染后端资格、独听意外进入默认混音的问题。Apple 离线图独立运行。导出后可同设备直通试听，此操作会替换当前队列。
- **空间分析**　增加 EM 与 WPE 独立测量、环境发送统计、置信保护分频图和 JSON 报告。晚场避让加入起音检测。原有 M 系列不变，附六组 J15 对照。
- **起播与实时输入**　分块播放使用渐增分析窗与最多四段的调度队列。实时输入复用音频缓冲。长曲仍需整曲磁盘暂存。输出绑定失败时停止，避免误送至其他设备。
- **客户端**　显示实际采样率与增益，修复旧 M/S 参数迁移、重复曲目队列标识、艺术家列表重复计算和大曲库反复写入。
- **可选下载环境**　新容器使用专用目录和固定镜像，可能需要重新登录。请先停止曾挂载主目录的旧容器。不会自动迁移或删除旧会话。

下载 DMG 及同名校验文件后，可在所在目录运行 `shasum -a 256 -c Jacket-0.15.0-build71.dmg.sha256`。预设包包含 M0–M7、N6/N7、J15-1 至 J15-6。导入前保存自己的搭配并调低音量。

[验证方法和限制](https://github.com/MAXYXAM12/Jacket/blob/main/Docs/Validation.md) · [对照预设](https://github.com/MAXYXAM12/Jacket/blob/v0.15.0/Experiments/015/README.md)

## English

Choose Jacket-0.15.0-build71.dmg for lower memory use on long tracks, smoother solo transitions and tracking-free WAV audition. The original tag and unsuffixed DMG are Build 70. WAV export isolates the Apple graph, keeps padding outside analysis, and defaults to the full mix. Direct audition replaces the queue and bypasses spatial processing. The release adds per-stage diagnostics, transient-aware late sends, shorter startup windows, bounded scheduling and reusable live buffers. Long tracks still require disk space. Stop older containers before setting up the private session directory. Hardware playback, sustained external input and subjective comparisons require separate verification.

Apple Silicon, macOS 14.2 or later. Ad-hoc signed, not notarized.
