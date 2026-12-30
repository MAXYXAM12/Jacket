# Jacket 技术文档 / Documentation

当前源码的技术入口，按主题组织。常规历史版本记录见 [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases)；0.18.1 为 `kimi` 分支本地验证版（未发 GitHub Release）。

| 主题 | 文档 |
| --- | --- |
| 设置与 DSP 架构 | [DSP 层级与设置说明](DSP-Hierarchy-and-Studio.md) · [内置预设说明](../Resources/Presets/README.md) |
| 设置与实际执行路径 | [参数与执行链审计](PipelineAudit.md) · [设置思维导图](Jacket-Settings-Mindmap.html) · [0.15.4 复审处置](Review-0.15.4.md) · [0.15.3 复审处置](Review-0.15.3.md) |
| 输入与采样率 | [外部输入](ExternalInput.md) · [SRC](SRC.md) |
| 空间探针与评测寻优 | [评测指标、寻优与留出验证方法](Spatial-Lab-Evaluation.md) · [方向扫描、转头对照与房间标定](Spatial-Probe.md) |
| 空间分析与模型 | [P/A 基础模型](PrimaryAmbientModel.md) · [P/A 实验](PrimaryAmbientLab.md) · [模型比较与复现](PA-Comparison.md) |
| 房间、双耳与头动 | [方向房间](DirectionalRoom.md) · [Spatial controls](Spatial14.md) · [SOFA / HRIR / BRIR](SOFA-HRIR-Reference.md) |
| 试听与性能 | [试听](Listening.md) · [验证范围](Validation.md) · [性能](Performance.md) |
| 研究实验与历史设计 | [分区 FFT](PartitionedFFTExperiment.md) · [双耳卷积核过渡](BinauralKernelTransitionExperiment.md) · [可复现测量](Benchmarks/) |
| 预设试听矩阵 | [当前试听矩阵](../Experiments/015/README.md) · [补充矩阵](../Experiments/015b/README.md) |

## 历史记录 / History

- [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases) — 安装包及各历史版本更新说明。
- [0.18.1（Build 94 本地验证版：菜单式设置、81 键目录、纯 DSP 相干中置、房间/布局精简、修正版 PHASE 可选实时后端回归与 4 预设更新，`kimi` 分支）](Release-0.18.1.md)
- [0.18.0（曲库随机全链路实测、环节精简与精简预设，`kimi` 分支）](Release-0.18.0.md)
- [0.17.1（设置重构、空间探针评测寻优与内置精选预设，`kimi` 分支）](Release-0.17.1.md)
- [0.14.1](https://github.com/MAXYXAM12/Jacket/blob/v0.14.1/Docs/Release-0.14.1.md) · [0.14.2](https://github.com/MAXYXAM12/Jacket/blob/v0.14.2/Docs/Release-0.14.2.md) · [0.15.0 / Build 71](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/Release-0.15.0.md) · [0.15.1](https://github.com/MAXYXAM12/Jacket/blob/v0.15.1/Docs/Release-0.15.1.md) · [0.15.2](https://github.com/MAXYXAM12/Jacket/blob/v0.15.2/Docs/Release-0.15.2.md) · [0.15.3](https://github.com/MAXYXAM12/Jacket/blob/v0.15.3/Docs/Release-0.15.3.md)
- [早期空间发展路线](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/SpatialRoadmap.md) · [0.15 / 0.16 历史检查点](https://github.com/MAXYXAM12/Jacket/blob/1061e88f74d009e8a2b20db533872ae3db23856a/Docs/Development-015-016-Checkpoint.md) — 历史设计资料，不作为当前能力说明。

发布维护说明：常规版本在验证通过后更新 `Docs/Release-<版本>.md` 并走 `main` / GitHub Actions 发布流程，发布流程拒绝覆盖既有 Release。**0.18.1 例外**：按本次要求不发布 GitHub Release、不推送 `main`，只在本地构建 DMG 并推送 `kimi` 分支；旧实验文档或历史索引中提及的已淘汰布局/路由/房间引擎（如五方向、独立环境床、NMF/WPE 精修）不代表 0.18.1 当前能力；Build 93 曾删除的 PHASE 后端已在 Build 94 以修正版实时实验后端做回（4 个内置精选预设仍默认 HRTF HQ），当前能力以 0.18.1 发布说明与 DSP 层级说明为准。
