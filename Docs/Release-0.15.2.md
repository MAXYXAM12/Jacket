# Jacket 0.15.2 · Build 73

Apple Silicon · macOS 14.2 或以上 · 临时签名，未经 Apple 公证

- 修复开关亮着但实际未生效的状态不一致：PHASE 下「五方向主声」显式禁用并在面板与信号路径中提示回退到前方双音箱；环境路径标注 PHASE 强制覆盖；PHASE 下注明已跳过后级 Apple Peak Limiter。
- 自定义 HRIR / BRIR 回退不再静默：当开启限幅器、房间、头动/手动偏航或采样率不匹配导致回退时，界面和播放状态逐条列出阻断原因，支持一键在草稿中满足条件；卷积生效期间禁用不参与渲染的距离与房间几何参数，仅保留方位角可调。
- 消除跨面板隐式冲突提示缺口：默认开启的「输出余量衰减」会禁用「流式分块分析」和「首批就绪后播放」，两侧面板均显示当前开关状态与原因；实时输入强制改用协方差模型时，在启动记录和分解算法选择处明确提示所选 Wiener/PCA 算法被替换。
- 清理重复与错位命名：快捷调节「主声保持」统一为「声像保真」，「瞬态保护」明确为「主声瞬态保留」，与「扩散瞬态保护」「房间湿声瞬态保护」区分；M/S 分频面板改用当前实际分频区间标签。
- 显示折算后的实际有效值：方向聚焦（× (1 − 声像保真²)）与目标协方差（× (1 − 声像保真)）在滑块旁显示有效数值；「在分频环境发送级应用目标协方差」明确提示参数已移至发送级、原残余去相关关闭；湿声电平与发送量叠乘及联动早/晚预算修正显示折算后电平。
- 修复 M/S 分频点单向棘轮：调整上方分频点不再永久改写下方输入框数值（`normalize()` 仅独立夹紧各分频点，`SpatialPrepConfig` 内部非破坏性地保证分频递增）。
- 房间与快捷调节一致性：房间开关在切换布局时同步保留状态；Side 房间发送为 0 时提示 Mid 独立发送仍在工作或 Jacket 房间无湿声输出；快捷「晚期空间」「早反射」在 Mid 发送有效或 Apple Reverb 引擎下正确显示；「独立晚混响」标注仅作用于分频校准房间；「房间尺度」在 Apple 引擎下标注为内置脉冲响应预设；响度开关改名为「响度对齐（只降不升）」，「估算峰值目标」标注为空间化前干声目标。
- 死参数清理与预设兼容：旧预设中的 yawSign、erLevel/erTone 字段不再读取或写入（移除 erToneFrequencyHz 对晚混响阻尼的隐式覆盖），hfSoften 旧开关仅在缺少新高频 Side 增益时一次性迁移，`next.mastering` 迁移到 `dsp.srcMode` 后不再重复写入；旧预设可继续导入，新保存的预设不再携带上述死字段。

[验证范围](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Docs/Validation.md) · [预设说明](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Experiments/015/README.md)

## English

Build 73 focuses on settings consistency and honest UI state. Ineffective switches no longer appear active without explanation: five-source front panning under PHASE, custom HRIR/BRIR fallbacks, streaming/progressive playback blocked by static level analysis, and forced covariance P/A on live input now surface their exact effective state and reasons. Shortcut names match advanced panels, sliders show image-preservation-discounted effective values, M/S crossovers no longer ratchet neighbouring draft fields, and room switching/shortcut activation respect Mid and Apple Reverb paths. Legacy preset fields (yawSign, erLevel/erTone, hfSoften switches, next.mastering) migrate safely where needed and are no longer serialized into newly saved presets. The Apple Silicon app is ad-hoc signed and unnotarized.
