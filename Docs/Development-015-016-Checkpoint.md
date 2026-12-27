# Jacket 0.15 / 0.16 开发检查点
此页保留早期检查点的记录，不代表当前交付范围；本版能力与限制见 [当前验证说明](Validation.md)。

基线：v0.14.0，Build 67，`a9698a8b499f45ddbdf9daae07b5bb3fcd2963bd`。这是实验源码，不是 0.15.0 或 0.16.0 正式候选，不覆盖已安装的 App。正式版本号、原有 M0–M7、默认音效、峰值保护、Apple 后端及玻璃音量条未修改。

## 0.15 整合

| 阶段 | 已落代码 | 尚未验收或实现 |
| --- | --- | --- |
| 0.15a | 输出变更对准备和播放回调做代际隔离；新设备需要不同准备率或旧轨仍在准备时重算，并保留待播放/暂停和 seek；完整且同率的轨可复用。单独导入文件只在父目录可读且明确不存在时进离线索引。新增合成信号分级诊断和严格的房间拟合。 | 实际 HAL / 独占恢复、Apple SRC、器材切换、头追及 Instruments 回归未运行。未单独拆出 NMF 与 WPE 两级的探针；未完成全局资源库/UI/设置整合、房间发送能量预算审计及播放端到端延迟。 |
| 0.15b | 新增 N6/N7，补齐固定姿态 2×2×2；32 个合成条件记录主声 NMSE、泄漏、环境保留和方向代理指标。新增默认关闭的「主声置信保护（实验）」，在 120–800 Hz 内利用跨带、跨帧及瞬态证据少送不确定的环境分量，作用在 NMF/WPE 前。 | 送声级协方差、多方向主声、置信图及实机盲听未完成。精修、房间和 HRTF 可能改变最终结果。 |
| 0.15c | 新增默认关闭的「中低频晚混响避让（实验）」，只对独立人工晚混响网络的激励做平滑的双声道联动调节，不直接修改干声、原录音环境声、ER 或已在衰减的尾声；覆盖双声道和八向晚场。短 FDN 无可靠拟合时保留曲线、留空读数。 | 未完成几何重新标定、FDN 再设计、常用宏控制及双耳/试听验证。房间图的测量仍分为设计值、网络响应与到耳机之前的双耳渲染响应；不要把数值混用。 |
| 0.15d | 新增固定容量预取队列参考实现；测试 340,000 个数据块、满队列背压和 seek 后拒收旧代。它只用于未来的控制/生产者侧，不能进入回调。 | 尚未接管 `WindowedPreparation`，所以当前 App 的长曲内存曲线不变。下一步把解码/重采样输入、重叠窗口、围绕 seek 的预卷及渲染端回收一起接入，再测 1/5/60 分钟和 Tap/BlackHole 的持续性。 |
| 0.15.0 | 无正式发布。 | 依原计划：先通过全量 macOS 回归和至少一轮实机试听。 |

## 0.16 自主双耳实验

- **0.16a**：本地 NetCDF 解包工具支持严格子集的二进制 SOFA SimpleFreeFieldHRIR 1.0/1.1；Swift 参考读取、转换坐标、确认左右耳、插值及物化显式 `Data.Delay`。与直接 FIR 做了完整合成验证。尚未统一 Apple/自研生产后端，也不支持所有 SOFA 几何、内嵌延迟对齐或任意采样率重采样。
- **0.16b**：固定块分区 FFT 卷积与直接 FIR 对照通过，覆盖六种块长、跨分区延时、尾声、重置和非法输入；尚无平滑滤波器切换、BRIR 播放导入或移动方向实测。
- **0.16c**：HpTF 参考 FIR 使用左右独立、正则化且增益有限的校正；合成零响应不做强行逆滤波。未接入输出，也没有个性化测量数据、Apple 权限或听感结论。

## 验证入口

请在源码目录运行。以下 Mac 命令不安装、不上传：
```sh
swift build -c release
swift run -c release --skip-build JacketChecks --spatial-dsp
swift run -c release --skip-build JacketChecks --spatial-14
swift run -c release --skip-build JacketChecks --pa-ablation
swift run -c release --skip-build JacketAnalyzer signal-probe Experiments/014/Presets/M0.json /tmp/Jacket-Probe.json
```

`signal-probe` 用内置双声道合成信号，不读音乐文件。只导出阶段名、帧范围、均方、峰值、粗分带能量和双声道相关性。独立晚混响才有单独测量面；前声道的混合房间层不会假装是单独 ER。该工具不测硬件或渲染延迟。

便携检查用 `bash Scripts/check-portable-development.sh`。SOFA 容器与直接 FIR 独立测试用 `bash Scripts/check-sofa-reference.sh`（需要 Python netCDF4；不加到 Jacket 的运行依赖）。

本次已有的验证：
- Swift 6.2.3 Linux 完成路由决策、分级信号统计、文件存在性、湿声激励、固定容量队列、分区 FFT 与 HpTF 单测；全部改动的 Swift 文件通过前端语法检查。
- 短 FDN/房间拟合及置信度在独立合成夹具校验；本机二进制 SOFA 夹具经 NetCDF→Swift→直接 FIR 验证，秒单位的延迟被拒绝。
- P/A 32 个条件的便携测试用测试版 FFT 接口替代 Accelerate，报告的 Float32 互补误差均不超过 `1e-6`；不能用这些结果宣称 Apple 输出或主观音质已过关。
- macOS 全量构建、Apple Spatial Mixer、物理设备、画音同步、延时/RSS 和实际听评仍未验证。

实机优先顺序：先复现准备中从支持 88.2 kHz 的设备切到不支持它的设备，以及暂停/seek/切回；再对 M0/M5/N6/N7 进行等响 A/B；最后验证新增开关与 Tap/BlackHole 的持续性。原 M 系列及同源 N6/N7 完整预设会关闭某些峰值保护，请先保存当前预设、降低音量。
