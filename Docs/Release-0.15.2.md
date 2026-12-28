# Jacket 0.15.2 · Build 73

Apple Silicon · macOS 14.2 或以上 · 临时签名，未经 Apple 公证。

- 合并本地设置可视化、空间快捷调整、房间开关及 0.15.2 两条修复分支。
- 播放诊断增加实际转换器、准备阶段、有效声源、PCM 抽样电平、渲染图、设备和回退信息；支持复制 JSON。
- 统一 M/S 有效分频、房间开关、P/A 与声源路由的互斥关系，清理预设死字段。
- PHASE 使用系统时钟并限制不兼容布局；HRIR/BRIR 可用联动 PCM 限幅；外部输入保留因果 P/A 算法选择。
- 统一整曲测量、分块分析和渐进起播规则，区分静态峰值保护与响度对齐。
- 合成 PCM 测试覆盖实际链路记录。Apple 图和物理设备仍需实机核对。

## English

This release consolidates local visualization and both settings-fix branches. The playback inspector now reports prepared PCM, actual SRC, effective processing, renderer connectivity, device state, fallback notes and a preparation timeline. Settings and DSP share crossover, room and scheduling rules. Hardware-independent regression checks are included; actual Apple spatial rendering and physical device verification remain separate.

[Pipeline audit](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Docs/PipelineAudit.md) · [Validation](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Docs/Validation.md)

Release package: ad-hoc signed local Apple Silicon build; offline regression checks passed. Apple spatial mixer tests were skipped because the local build environment could not access the component. SHA-256 verification file included.
