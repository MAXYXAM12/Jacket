# Jacket

**原生 macOS 音乐播放器：可定制的 2× FIR 升频、P/A 主声环境分解空间音频、L/C/R 相干中置、头动追踪与空间探针评测寻优。**

[English](README.en.md) · **[下载 Jacket 0.18.0 正式版](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0)** · [内置预设说明](Resources/Presets/README.md) · [DSP 层级与设置说明](Docs/DSP-Hierarchy-and-Studio.md) · [验证报告](Docs/Report-kimi.md)

Jacket 面向 Apple Silicon Mac，把本地音乐播放、精细的重采样滤波、主声/环境（P/A）分离渲染、双耳 HRTF 空间化、房间声学、头动追踪以及一套数字域「空间探针」评测寻优工具整合在同一个原生 App 中。

---

## 重要：安装前请先彻底卸载旧版本

**0.18.0 正式版不考虑与旧版本（含此前所有预览版、`0.16.x`、`0.17.x` 与 `0.18.1` 本地验证构建）的配置兼容性。** 本版重构了参数目录（精简为 81 键）、预设格式与设置界面，移除了 Music Understanding、NMF/WPE 精修、若干旧布局/路由/房间分支。直接覆盖旧 App 或沿用旧偏好与本地状态，可能残留已删除字段或语义已变的参数。

**请按下面步骤彻底卸载旧版后全新安装**（只清理 Jacket 自身数据，**不会删除磁盘上的音乐文件**；若旧版里有想保留的自建预设，请先导出 JSON 备份）：

1. **退出 Jacket**（`⌘Q` 或菜单栏退出）。
2. **删除旧 App**：
   ```bash
   sudo rm -rf /Applications/Jacket.app
   ```
3. **清除旧偏好与 Jacket 本地状态**：
   ```bash
   defaults delete app.jacket.audio 2>/dev/null || true
   rm -f ~/Library/Preferences/app.jacket.audio.plist
   rm -rf ~/Library/Caches/app.jacket.audio
   rm -rf "$HOME/Library/Application Support/Jacket"
   rm -rf "$HOME/Library/Saved Application State/app.jacket.audio.savedState"
   ```
   > `Application Support/Jacket` 内含 Jacket 的曲库索引 `Library.json`、自建预设与空间标定记录；清除后首次启动重新添加音乐文件夹即可重建索引，原始音频不受影响。
4. **全新安装**：从 [Releases](https://github.com/MAXYXAM12/Jacket/releases/latest) 下载 `Jacket-0.18.0.dmg`，挂载后把 `Jacket.app` 拖入 `/Applications`（应用程序）文件夹。
5. **首次启动**：本版为 Apple 芯片构建、ad-hoc 临时签名（未公证），要求 **macOS 14.2+ / Apple Silicon**。如系统提示无法验证开发者，请右键 App 选「打开」，或执行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/Jacket.app
   ```
   下载后可用 `shasum -a 256 -c Jacket-0.18.0.dmg.sha256` 核对安装包完整性。

> **电平提示**：8 个内置精选预设均为纯线性输出（关闭整曲峰值余量、响度归一与后级限幅），**假定 Jacket 之后 Core Audio 链路有充足数字衰减**。真峰值（dBTP）只作显示，不触发自动限幅；若直推无衰减功放，请在「输出与电平」手动开启保护。

---

## 核心能力

- **P/A 主声 / 环境分解与 5 种模型选择**：经典 PCA、稳健 Wiener、协方差 v1、Wiener P2、APES（含主声置信保护、声像保真/起音/低频保护参数，只在对应模型实际读取时显示为生效）。
- **环境路由与参数声源映射**：四声道环境床（`.quad`）、四向扩散（`.diffuse`）、独立侧后方点源（`.points`），支持 E6 参数场景扩散映射与 Mid/Side 独立发送。
- **前方布局与 L/C/R 纯 DSP 相干中置**：自适应双音箱前方摆位、虚拟双音箱等布局，配合 L/C/R 独立中置稳定居中人声与乐器结像，抑制幻像中心左右漂移。
- **两类房间引擎**：轻量自然的 `Apple Reverb`（工厂房间预设 + 发送/电平），以及 `分频镜像 + Jacket 晚混响`（几何早期反射 + 8 向 FDN 晚场、RT60 与阻尼可调）。Apple 模式不读取 FDN 专属 RT60/阻尼参数。
- **双耳渲染与头动追踪**：默认 `HRTF HQ`（Apple 高保真 HRTF，支持离线 WAV 导出与数字探针），支持自定义 HRIR/SOFA；头动追踪支持灵敏度 **0.2×–3.0×**、平滑/预测与最大偏航限制。另提供可选实时实验后端 `PHASE`（边界见下文）。
- **2× FIR 升频与分源家族滤波**：44.1 kHz 与 48 kHz 源家族使用各自最优 Halfband 规格；支持 Kaiser 窗 sinc 与 Apple 转换器、非整数倍目标自动回退，以及面向外置 DAC 的设备感知采样率策略。
- **外部实时输入**：支持系统/外部音频输入空间化，实时因果分解 + ±3000 ppm ASRC 时钟伺服（固定 HRTF HQ、前方双音箱拓扑，边界详见 [Docs/ExternalInput.md](Docs/ExternalInput.md)）。
- **离线 WAV 导出**：导出 Jacket 空间与双耳渲染后的高采样率 WAV 文件，便于在其它设备或播放器上对比试听。
- **空间探针与评测寻优**：内置数字域体检、参数统筹寻优、曲库抽样实测、方向/转头与房间标定、链路一致性检查五类工具，让参数组合由实测指标反推验证。

## 设置界面结构（0.18.0 重构版）

设置窗口支持**自由放大缩小**，侧栏支持搜索功能或参数并直达控件。草稿修改后点击底部「应用更改」生效，可随时「撤销」。

- **声音主页**：聆听宏观控制与当前处理概览。
- **参数预设**：浏览/搜索内置精选预设、应用、导入/导出与备份个人预设库。
- **空间调校**（菜单式四模块，**不显示任何 L 编号**）：
  1. `分解与保护` — 空间开关、P/A 分解模型选择与模型专属保护；
  2. `环境发送` — 环境形态、Mid/Side 发送与环境角；
  3. `前方布局` — 前方拓扑、张角/半径、串音与 L/C/R；
  4. `房间声学` — 房间开关、引擎选择与对应生效参数。
- **双耳与头动**（独立侧栏，菜单式两模块）：
  1. `双耳渲染` — `HRTF HQ` / 实验 `PHASE` 后端、自定义 HRIR 等；
  2. `头动追踪` — 追踪开关、**灵敏度（0.2×–3.0×）**、手动偏航、平滑与预测。
- **探针与评测**：`体检与对比`、`统筹寻优`、`曲库实测`、`方向与标定`、`链路检查` 五个标签页。四个目标视角：`外部化 · 宽场高分离`、`算法与保真最优`、`均衡日常聆听`、`中心结像稳定`。支持零渲染即时静态体检与一键陷阱修复。
- **输出与电平 / 升频与滤波 / 外部输入**：设备选择、Hog 独占与时钟策略、整曲峰值余量/响度归一/后级限幅、升频倍率/滤波器/设备策略与实时滤波预览、外部输入配置。
- **播放诊断 / 外观 / 关于 Jacket**：运行状态与缓冲诊断、外观偏好与版本信息。

## 8 个内置精选预设

所有内置预设统一采用 `HRTF HQ` + Jacket 2× 升频（44.1k 族 Halfband 19 kHz/120 dB、48k 族 Halfband 19 kHz/140 dB）+ 纯线性电平。完整参数表与留出集实测数据见 [内置预设说明](Resources/Presets/README.md)。

| 预设 | 方向 | 一句话定位 |
| --- | --- | --- |
| **EXT-1 · 稳健环绕外部化** | 外部化 | 稳健 Wiener + 四声道环境床 + 轻 Apple `smallRoom`，头追开、灵敏度 **2.0** |
| **EXT-2 · P2 清透宽场** | 外部化 | Wiener P2 + 四声道环境床，分离更清透、染色低，头追开、灵敏度 **2.0** |
| **FID-1 · 经典 PCA 保真** | 算法与保真 | 经典 PCA + 极低环境发送（Mid 0.12/Side 0.30）+ 干房，耳谱误差与梳状最低一档 |
| **FID-2 · v1 置信保真** | 算法与保真 | 协方差 v1 + 主声置信保护 + 极低环境发送 + 干房，保真均衡可控 |
| **CTR-1 · 人声钉心** | 中心结像稳定 | 协方差 v1 + 纯 DSP L/C/R（0.22）+ 保守环境发送 + 干房，人声钉在正前方 |
| **CTR-2 · 稳心宽场** | 中心结像稳定（偏宽场） | L/C/R（0.26）+ 高 Side 发送补宽（1.00）+ 轻 Apple 房间，稳心同时兼顾宽度 |
| **CIN-1 · 极端沉浸影院** | 极端沉浸环绕（影音） | E6 环绕扩散 + L/C/R 稳对白（偏角约 0.25°）+ 8 向 FDN 低频厚厅堂，渐进流式起播 |
| **OUT-1 · 低频极限外化** | 极限外部化 | ±118° 独立侧后点源 + ±55° 前角 + Apple `mediumHall` 平滑厅堂（已彻底去除离散回声），低频饱满外推 |

## 升频、采样率与 Hog 独占策略

- **为什么预设统一配套 2×**：干净 Apple HRTF HQ 在 2×（如 48k → 96k）渲染比原生 48 kHz 在 16 / 18 / 19 / 20 kHz 多保留约 **+0.64 / +1.60 / +2.29 / +3.06~3.65 dB** 高频能量（8 kHz 以下差异 ≤0.02 dB）。
- **分家族 Halfband 与回退**：精确 2× 时用 Halfband（44.1k 族 19k/120dB、48k 族 19k/140dB，均为 65 taps、0.01 dB 纹波、线性相位）；目标非 2× 且基础滤波是 Halfband 时，自动回退到 Kaiser 18 kHz/120 dB 线性相位多相核。播放、导出与设置页预览共用同一核规格函数。
- **外置 DAC 设备感知策略**：
  - 只开升频、不开空间：默认升到设备报告的最高采样率（`.deviceMaxRate`，默认带 192 kHz 内存保护护栏，可一键关闭至 384 kHz 硬上限，也可改同族最高倍率）；
  - 开启空间音频：目标率一律限制为**最高 2× 家族目标**，关闭空间后恢复原偏好。
- **升频位置**：保持「先 SRC 升频到目标率 → 再做空间 P/A 与 HRTF HQ」（方案 A），而非源率先做双耳 HRTF 再升频（方案 C）；后者在超声镜像、高频音色与时变头动下均更差（实测见 [Docs/SRC.md](Docs/SRC.md)）。
- **Hog 与输出时钟三项策略**：
  1. **PHASE 自动旁路 Hog**：PHASE 引擎内部输出走 macOS 系统默认设备，而 Hog 会导致系统默认切换。PHASE 下 Jacket 自动释放 Hog（保留 Hog 偏好，切回 HRTF HQ 恢复），并等待系统默认设备与标称率稳定后再排程，避免串到扬声器；
  2. **非 Hog 自动同步标称采样率**：未开 Hog 且未被其它程序独占时，自动把设备标称采样率同步到 Jacket 输出目标率，减少 Core Audio 隐性 SRC；
  3. **Hog 暂停自动释放**：默认暂停超过 1.5 秒自动释放 Hog，恢复播放自动重独占并锁回原目标采样率（可在「输出与电平」关闭）。

## 空间探针与评测寻优

「探针与评测」不只是跑一个固定角度或固定曲目的分数，而是多视角交叉验证：

- **体检与对比**：先跑零渲染静态规则检查（发现未生效参数、无效开关或电平配置提示，支持一键修复），再对勾选的候选做真实离线数字渲染，按 4 个目标视角拆解结像、外部化、分离度、音色与稳定性得分。
- **统筹寻优**：在给定目标与约束下搜索参数组合，再回写到空间草稿试听。
- **曲库实测与留出方法**：支持用本机真实曲库样本评测。Jacket 的预设选型方法区分调参开发集与从未参与调参的独立留出集，防止针对特定角度或特定曲风过拟合。
- **多维感知代理指标**：除 IACC、ILD/ITD、耳谱误差、梳状纹波、Si-SDR 外，还引入语音清晰度 C50、音节爆发静音间隙回声峰值（用于抓「可闻回声重说」）、低频量感与相关性、人声偏角误差与动态转头漂移（`CenterLockProbe`）等指标。
- **测量边界**：数字评分基于 Apple 双耳渲染器与参考 HRTF，不能替代个人 HRTF、耳机频响与主观偏好；重要搭配请结合 WAV 导出或实听确认。详细方法见 [Docs/Spatial-Lab-Evaluation.md](Docs/Spatial-Lab-Evaluation.md) 与 [Docs/Spatial-Probe.md](Docs/Spatial-Probe.md)。

## 精度模型与 PHASE 边界

- **浮点精度**：Jacket 自写核心 DSP 内核（STFT、协方差/分解、滤波器设计、FIR、FDN、矩阵运算）大多以 Swift `Double`（Float64）计算与保存状态；跨模块音频总线与 `AVAudioEngine` 节点连接为 `Float32`（`.pcmFormatFloat32`）。因此不能笼统说整条链路都是 Float64，也不是单精度核算——属于「Float64 内核 + Float32 总线」架构。
- **PHASE 边界**：PHASE 是本机实时实验后端，仅用于非手动渲染的本地播放；不支持离线 WAV 导出（PHASE SDK 在 macOS 无离线 PCM 拉流接口）、不支持外部实时输入、不挂 Jacket 后级限幅。PHASE 下房间由 PHASE 自带空间混响接管（4 个生效参数）。探针与离线评测涉及 PHASE 时使用明确标注的代理口径。8 个内置预设全部使用 `HRTF HQ`。

## 从源码构建

环境要求：Apple Silicon Mac、macOS 14.2+、安装 Xcode / Swift 工具链（与 `Package.swift` 的 macOS 14.2 部署目标兼容）。

```bash
# Release 构建并执行打包内全部 24 项门禁、签名与 DMG 制作
zsh Scripts/package.sh --dmg
```

产物输出在 `dist/` 目录（`Jacket-<版本>.dmg`、`.sha256`、`-Presets.zip` 等）。便携性检查可单独运行：

```bash
bash Scripts/check-portable-development.sh
```

## 文档与许可

- [0.18.0 发布说明](Docs/Release-0.18.0.md) · [验证与选型报告](Docs/Report-kimi.md)
- [DSP 层级与设置说明](Docs/DSP-Hierarchy-and-Studio.md) · [内置预设说明](Resources/Presets/README.md)
- [SRC 与升频位置实验](Docs/SRC.md) · [外部输入](Docs/ExternalInput.md) · [试听指南](Docs/Listening.md) · [验证范围](Docs/Validation.md)
- 开源许可证见 [LICENSE](LICENSE)，第三方组件声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [NOTICE](NOTICE)。
