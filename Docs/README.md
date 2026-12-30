# Jacket 技术文档

当前 `main` 正式版 **Jacket 0.18.0 (100)** 的技术入口。正式安装包与下载说明见 [GitHub Releases（v0.18.0）](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0)。

| 主题 | 文档 |
| --- | --- |
| 本版发布与验证 | [0.18.0 发布说明](Release-0.18.0.md) · [验证与选型报告](Report-kimi.md) |
| 设置与 DSP 架构 | [DSP 层级与设置说明](DSP-Hierarchy-and-Studio.md) · [内置预设说明](../Resources/Presets/README.md) · [参数与执行链审计](PipelineAudit.md) |
| 输入与采样率 | [外部输入](ExternalInput.md) · [SRC 与升频位置](SRC.md) |
| 空间探针与评测寻优 | [评测指标、寻优与留出验证方法](Spatial-Lab-Evaluation.md) · [方向扫描、转头对照与房间标定](Spatial-Probe.md) |
| 空间分析与模型 | [P/A 基础模型](PrimaryAmbientModel.md) · [P/A 实验](PrimaryAmbientLab.md) · [模型比较与复现](PA-Comparison.md) |
| 房间、双耳与头动 | [方向房间](DirectionalRoom.md) · [空间控制说明](Spatial14.md) · [SOFA / HRIR / BRIR](SOFA-HRIR-Reference.md) · [自适应扩散](AdaptiveDiffusion.md) |
| 试听、验证与性能 | [试听](Listening.md) · [验证范围](Validation.md) · [性能](Performance.md) · [可复现测量](Benchmarks/) |
| 研究实验与试听矩阵 | [分区 FFT](PartitionedFFTExperiment.md) · [双耳卷积核过渡](BinauralKernelTransitionExperiment.md) · [试听矩阵](../Experiments/015/README.md) · [补充矩阵](../Experiments/015b/README.md) |

部分实验与研究笔记记录的是特定历史实验条件；若其中提及的布局、路由、房间引擎或参数键与当前版本不一致，以 [DSP 层级与设置说明](DSP-Hierarchy-and-Studio.md) 与 [内置预设说明](../Resources/Presets/README.md) 为准。0.18.0 已移除 Music Understanding、NMF/WPE 精修、独立中置旧多选项之外的冗余分支与旧 L 编号展示，参数目录精简为 81 键。

## 发布维护说明

- 正式版发布前更新 `Resources/Info.plist` 的 `CFBundleShortVersionString` 与 `CFBundleVersion`，并编写对应的 `Docs/Release-<版本>.md`。
- 所有开发合入 `main`；仓库只保留 `main` 分支与正式版本 tag。
- `.github/workflows/publish.yml` 仅支持手动 `workflow_dispatch`（要求在 `main` 上运行），拒绝覆盖同名 tag 的既有 Release；日常推送 `main` 由 `macOS checks` 执行回归检查。
