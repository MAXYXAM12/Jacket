# Jacket 0.16.3 · Build 80

- 自适应空间增强提供三个本地分解模型。默认使用均衡 v1，另可试用环境分离 Wiener P2 和方向先验 APES。PCA、稳健 Wiener 和五类后验 E4 保留旧预设兼容。建议切换前另存搭配。
- APES 在整曲和分块处理中使用声像保真参数，方向证据不足时减弱修正。P2 接入 E7 八频带先验平滑，默认关闭。E7 分析省去临时整曲输出和逆变换。
- 分解模型与精修组合分开选择，显示本地配置、实时输入限制及去相关实际生效位置。外部输入继续使用因果分析。
- 乐器辅助改用原生 Music Understanding 接口，移除可能导致分析进程崩溃的手工调用。需 macOS 27，系统或分析服务不可用时沿用 DSP。

[模型比较和复现方法](https://github.com/MAXYXAM12/Jacket/blob/v0.16.3/Docs/PA-Comparison.md)

### English

Choose Balanced v1, Wiener P2 or prior-guided APES for local P/A. Existing presets retain the three retired engines. APES now respects image preservation, and P2 supports optional E7 smoothing. Instrument guidance uses the native macOS 27 SDK with a DSP fallback.

Apple Silicon · macOS 14.2+ · Ad-hoc signed, not notarized. Install the DMG. The presets ZIP is optional.
