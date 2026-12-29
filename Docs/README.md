# Jacket 技术文档 / Documentation

当前源码的技术入口，按处理层级组织。版本记录见 [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases)。

| 主题 | 文档 |
| --- | --- |
| 设置与 DSP 层级重构 | [DSP 层级与设置说明](DSP-Hierarchy-and-Studio.md) · [内置预设说明](../Resources/Presets/README.md) |
| 设置与实际执行路径 | [参数与执行链审计](PipelineAudit.md) · [设置思维导图](Jacket-Settings-Mindmap.html) · [0.15.4 复审处置](Review-0.15.4.md) · [0.15.3 复审处置](Review-0.15.3.md) |
| 输入与采样率 | [外部输入](ExternalInput.md) · [SRC](SRC.md) |
| 空间探针与评测寻优 | [评测指标、寻优与留出验证方法](Spatial-Lab-Evaluation.md) · [方向扫描、转头对照与房间标定](Spatial-Probe.md) |
| 空间分析 | [P/A 基础模型](PrimaryAmbientModel.md) · [P/A 实验](PrimaryAmbientLab.md) · [环境扩散](AdaptiveDiffusion.md) |
| 房间、双耳与头动 | [方向房间](DirectionalRoom.md) · [Spatial controls](Spatial14.md) · [SOFA / HRIR / BRIR](SOFA-HRIR-Reference.md) |
| 试听与性能 | [试听](Listening.md) · [验证范围](Validation.md) · [性能](Performance.md) |
| 研究实验 | [分区 FFT](PartitionedFFTExperiment.md) · [双耳卷积核过渡](BinauralKernelTransitionExperiment.md) · [可复现测量](Benchmarks/) |
| 预设 | [当前试听矩阵](../Experiments/015/README.md) · [补充矩阵](../Experiments/015b/README.md) |

## 历史记录 / History

- [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases) — 安装包及各版本更新说明。
- [0.18.0（曲库随机全链路实测、环节精简与精简预设，`kimi` 分支）](Release-0.18.0.md)
- [0.17.1（设置重构、空间探针评测寻优与内置精选预设，`kimi` 分支）](Release-0.17.1.md)
- [0.14.1](https://github.com/MAXYXAM12/Jacket/blob/v0.14.1/Docs/Release-0.14.1.md) · [0.14.2](https://github.com/MAXYXAM12/Jacket/blob/v0.14.2/Docs/Release-0.14.2.md) · [0.15.0 / Build 71](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/Release-0.15.0.md) · [0.15.1](https://github.com/MAXYXAM12/Jacket/blob/v0.15.1/Docs/Release-0.15.1.md) · [0.15.2](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Docs/Release-0.15.2.md) · [0.15.3](https://github.com/MAXYXAM12/Jacket/blob/v0.15.3/Docs/Release-0.15.3.md)
- [早期空间发展路线](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/SpatialRoadmap.md) · [0.15 / 0.16 历史检查点](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/Development-015-016-Checkpoint.md) — 历史设计资料，不作为当前能力说明。

发布维护：在 main 上完成验证并更新 `Docs/Release-<版本>.md`，通过 GitHub Actions 手动运行 Publish Jacket，或发布经过验证的本机打包产物。无需维护永久 release 分支。发布流程拒绝覆盖既有 Release。
