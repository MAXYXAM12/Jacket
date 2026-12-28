# Jacket 0.15.4 · Build 75

Apple Silicon · macOS 14.2 或以上 · 临时签名，未经 Apple 公证。

- 修复自定义 HRIR / BRIR 干声与卷积后重复峰值衰减；固定头位播放/WAV 导出仅在实际双耳 PCM 上检查峰值上限。
- 统一 PHASE 与 AV 的环境点声源方位计算；PHASE 保持两点有效路由。
- 分频发送协方差开关、实际有效读数与 DSP 共用判定；跨页条件不满足时置灰并保留偏好。
- 起播方式移至空间音频概览；峰值目标按静态真峰值或自定义采样峰值标注 dBTP/dBFS。
- 根据采集端配置快照避免不必要的头动追踪重配；明确 M/S 房间预览标签。
- 修复 makehybrid 生成的 FinderInfo 元数据；增加成品严格签名验证与随包预设新版导出往返验证。

## English

Corrects duplicate dry and rendered peak attenuation for custom HRIR/BRIR, shares point-source geometry between PHASE and AV, aligns covariance UI with effective DSP, moves playback preparation to Overview, distinguishes sample peak (dBFS) from estimated true peak (dBTP), and deduplicates capture configuration. Packaging cleans synthetic HFS+ FinderInfo and validates signatures and canonical portable presets.

[逐条复审 / Review disposition](https://github.com/MAXYXAM12/Jacket/blob/v0.15.4/Docs/Review-0.15.4.md) · [Validation](https://github.com/MAXYXAM12/Jacket/blob/v0.15.4/Docs/Validation.md)
