# Jacket 0.16.0 · Build 77

- **空间分解**　自适应空间增强 → P/A 分解 → 协方差模型，可选五类后验 Wiener 和先验 APES。经典路径仍为默认，旧预设无需转换。
- **声场与连续性**　新增分块环境先验、参数化五方向与四向扩散、软头动限位等可选实验。修正长曲环境先验停留在开头的问题，优化五方向权重运算，并保持四向扩散左右镜像对称。
- **测量**　支持在独立进程中扫描 Apple 双耳响应并导出 JSON。报告用于分析数字输出，无法代替真实听觉评价。
- **设置与预设**　显示实际发送和有效算法，应用前提示差异，保留 0.15.5 的损坏预设库恢复与 PHASE 修复。

[功能范围与试听方法](https://github.com/MAXYXAM12/Jacket/blob/v0.16.0/Docs/Spatial-016.md) · [English guide](https://github.com/MAXYXAM12/Jacket/blob/v0.16.0/README.en.md)

Apple Silicon · macOS 14.2+ · 临时签名，未经 Apple 公证。下载 DMG 安装，预设 ZIP 可选。实验模型仅供对照，尚无真人盲听优胜结论。
