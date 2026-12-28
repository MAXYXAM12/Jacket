# Jacket 0.15.1 · Build 72

Apple Silicon · macOS 14.2 或以上 · 临时签名，未经 Apple 公证

- 修复启用分块 P/A 后导出仍走整曲分析的问题。导出尾声沿用同一房间状态，写入后回读并核对双耳 PCM。
- 新增可选的五方向主声和早反射、晚混响联动。置信保护减少对同一瞬态和中心声像的重复抑制。旧预设可以继续导入。
- 双耳脉冲测量增加能量时间曲线、六频带 IACC 及直达、早反射和晚混响能量占比。
- 细化实际渲染路径、SRC 回退和截断提示。内置输出同率直通时可提前排程下一首。
- 分块导出仍需临时磁盘。PHASE、实时输入和物理音量不纳入离线复听。请先保存原有搭配，逐项切换实验功能。

[验证范围](https://github.com/MAXYXAM12/Jacket/blob/v0.15.1/Docs/Validation.md) · [预设说明](https://github.com/MAXYXAM12/Jacket/blob/v0.15.1/Experiments/015/README.md)

## English

Windowed export now follows the playback analysis plan and verifies WAV samples on readback. Optional five-source panning and linked room sends complement a revised confidence guard. The binaural probe adds an energy-time curve and band metrics. Eligible same-rate tracks can be queued in advance on native direct output. Long windowed tracks still require temporary disk space. The Apple Silicon app is ad-hoc signed and unnotarized.
