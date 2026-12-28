# Jacket 0.15.3 · Build 74

Apple Silicon · macOS 14.2 或以上 · 临时签名，未经 Apple 公证。

- 修正自定义 HRIR / BRIR 卷积后的峰值目标：静态保护测量实际双耳 PCM，联动采样峰值限幅使用电平页目标。干声与双耳后级统计分开显示。
- 修复旧 Monitor 布局的房间偏好迁移，以及部分 JSON 的重复高频 Side 衰减。
- Apple Reverb 控件明确控制整段湿声，房间有效发送、预览和快捷调节一致。
- 实时 P/A、渐进起播、电平、基础分解、Crossfeed 提示与实际 DSP 对齐；便携预设剥离隐藏覆盖字段，保留当前布局有效值。
- 统一推荐干声复位参数，修正实时输入中置提示、手动头位校准和反射预览的选择边界。
- 新增迁移、房间状态、便携预设及多个自定义 BRIR 峰值目标的合成回归检查。

## English

This corrective release aligns custom HRIR/BRIR sample limiting and whole-track estimated true-peak protection with the configured ceiling. Dry and rendered PCM statistics are reported separately. It fixes legacy Monitor and high-frequency Side migration, clarifies Apple Reverb's whole-wet-stage controls, corrects live algorithm and scheduling descriptions, canonicalizes portable presets and improves mode reset and preview state. The release includes synthetic regression checks; Apple spatial rendering and physical audio hardware remain a separate verification boundary.

[复审逐条处置 / Review disposition](https://github.com/MAXYXAM12/Jacket/blob/v0.15.3/Docs/Review-0.15.3.md) · [Validation](https://github.com/MAXYXAM12/Jacket/blob/v0.15.3/Docs/Validation.md)
