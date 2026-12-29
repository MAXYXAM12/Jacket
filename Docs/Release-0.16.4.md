## 空间探针与设置重构

- 设置侧栏支持搜索。自适应模式将分解、前方声场和环境声分开，Mid、Side 与总发送量集中在「环境声」。
- 打开「设置 → 空间探针」即可扫描 Apple 双耳数字输出。支持 44.1、48、88.2、96 kHz，可查看方向曲线、频响和模拟转头对照，导出或重新打开方向扫描 JSON。
- 「声场与房间标定」比较声像分配和环境扩散。候选房间可写入草稿，确认后再应用。修正正前方测点、侧后方覆盖、三向声像权重与快速 / 精细缓存混用。
- 本版沿用正式版曲库与设置。Probe Lab 用户可先导出预设和方向扫描，再在正式版导入。

[使用指南](https://github.com/MAXYXAM12/Jacket/blob/v0.16.4/Docs/Spatial-Probe.md) · [设置思维导图](https://github.com/MAXYXAM12/Jacket/blob/v0.16.4/Docs/Jacket-Settings-Mindmap.html)

## Spatial Probe and settings

Search settings by keyword and adjust P/A, front geometry and ambience separately. Compare offline binaural scans, simulate listener yaw, reopen JSON reports and review room candidates before applying them. The probe measures digital renderer output only. It does not measure headphones or personal perception.

Apple Silicon · macOS 14.2+ · Ad-hoc signed, not notarized. Install Jacket-0.16.4.dmg. Presets are optional.
