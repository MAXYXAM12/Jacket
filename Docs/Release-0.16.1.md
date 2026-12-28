# Jacket 0.16.1 · Build 78

- **乐器辅助修复**　修复用 macOS 26.5 SDK 构建时因编译期 `canImport(MusicUnderstanding)` 裁掉分析代码、导致乐器活动曲线为空的问题。改为运行时检测框架并弱链接调用 Music Understanding；现在用 26.5 或 27.3 SDK 构建都能在本系统支持时返回人声、鼓、贝斯活动曲线。低于 macOS 27 的系统仍按原设计回退纯 DSP。部分容器资产分析失败时自动转本地 PCM 再试一次。
- **APES 左右镜像对称**　先验 APES 的幅度比求解由固定左声道参照的未归一化二次型改为尺度不变的 Rayleigh 商，分离角度与浓度权重也改为对称形式。交换左右输入再换回结果，数值保持等变。
- **构建兼容性**　修正 `SpatialRenderer` 在 Swift 6.4 编译器搭配 26.5 SDK 时误用 27.0 接口 `connectNode` 的编译错误，26.5 构建在 macOS 27 上仍保留连接错误上报。
- **测试门槛**　`--apple-music-analysis` 在音乐能力开启时强制断言活动曲线非空，避免空结果误判通过；新增 APES 解析解与端到端左右互换测试。

[功能范围与试听方法](https://github.com/MAXYXAM12/Jacket/blob/v0.16.1/Docs/Spatial-016.md) · [English guide](https://github.com/MAXYXAM12/Jacket/blob/v0.16.1/README.en.md)

Apple Silicon · macOS 14.2+ · 临时签名，未经 Apple 公证。乐器辅助需 macOS 27 及系统自带 Music Understanding 框架。下载 DMG 安装，预设 ZIP 可选。实验模型仅供对照，尚无真人盲听优胜结论。

验证说明：已用 SDK 26.5 与 27.3 分别构建验证 16 秒测试音频返回非空曲线、APES 端到端左右互换逐位一致，并通过组合门 A–H、Nextgen 与打包回归。合成信号与客观指标结果不代表真实耳机上的主观偏好。
