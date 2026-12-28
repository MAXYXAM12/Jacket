# Jacket · 设置与处理链对照

范围：0.15.4（Build 75）。本文件是工程审计索引，不是音质结论。实际播放诊断以准备好的 PCM 元数据及已连接的图为准，空间设置预览以草稿为准，两者不混用。

## 1. 输入到输出

| 层 | 参数的唯一职责 | 主要执行入口 | 可观测信息 |
| --- | --- | --- | --- |
| 音源 | 本地、导出复听、Process Tap、BlackHole 互斥；外部输入独立快照 | AudioPlayer / LiveInputSession / AudioPipeline | 源规格、输入方式、时钟、帧数 |
| SRC | 倍率、Jacket FIR 或 Apple 转换；同采样率旁路 | AudioPipeline / SRCMode | 实际转换器、目标采样率、FIR 概要、回退事件 |
| 静态电平 | 整曲向下响度对齐、干声峰值检查；区别于输出音量与限幅 | AudioPipeline / PlaybackPlan | 是否启用、实际干声衰减 |
| 分析 | 无空间、Crossfeed、虚拟双音箱、M/S、环境床、自适应布局互斥；P/A 只在自适应使用 | SpatialPrepConfig / SpatialPreprocessor / LiveSpatialProcessor | 实际分析方法、是否旁路、有效参数 |
| 分配 | M/S 独立中置及四段 Side；P/A 声像保真、环境发送、连续五方向或者中置；环境扩散是路由，不是第二次 P/A | SpatialPreprocessor / SpatialScene / ResidualRouting | 几何预览、分频、实际各声源及环境 PCM 电平抽样 |
| 房间 | 全局房间开关；Jacket 离线房间、Apple Reverb、分频镜像及 PHASE 各自按支持布局选用；Jacket 晚场开关独立，Apple Reverb 总湿声开关 | SpatialRoomProcessor / DirectionalRoom / SpatialRenderer | 有效发送、晚场模式、RT60 与路径图、双耳合成测量 |
| 双耳 | Apple Auto/HRTF HQ/PHASE 互斥；满足条件时自定义 HRIR/BRIR 取代系统 HRTF | SpatialRenderer / OfflineHRIRPlayback | 实际图连接、声源数量、回退原因、自定义双耳 PCM |
| 头动 | 固定／摄像头或耳机追踪／手动测试；各姿态源独立校准 | AudioPlayer / SpatialRenderer | 当前追踪状态、姿态、镜像方向修正 |
| 输出 | 空间余量、镜像衰减、节点增益、可选限幅、Hog／系统路由 | AudioPlayer / OutputDeviceManager / SpatialRenderer | 实际节点增益、设备名及时钟、输出格式、路由状态 |
| 调度 | 整曲或分块分析、是否渐进交付；归一化先测量，峰值检查限制渐进，PHASE 整曲 | PlaybackPlan / PreparationWork / AudioPlayer | 起播状态、准备事件时间线、分块进度 |

## 2. 不变量与合并取舍

- 不对用户存储的三个 M/S 分频点做破坏性的连锁修改；在 DSP 配置处保证分频点有效递增。
- 房间开关保存全局偏好，切换布局不隐式打开房间。Apple Reverb、PHASE 与 Jacket 房间有明确有效状态，零发送不等于开启湿声。
- 目标协方差在残余分析或方向发送级之间选择（发送级需要协方差模型、多频扩散量非零、声像保真小于 1），避免重复施加。高声像保真会缩减方向聚焦和目标协方差的有效值；输入参数与有效值分开。
- PHASE 不使用普通 HAL 独占路由，环境路线强制为独立两点声源，不包含五方向和后级 Apple Peak Limiter。切换 PHASE 会重新准备受采样率约束的 PCM。PHASE 不支持 WAV 离线渲染。
- HRIR/BRIR 是固定头位干声双音箱的替代渲染器，匹配采样率、十分钟以内，房间和头动关闭。HpTF 仅在适配的数据集生效。可选联动 PCM 限幅，阈值采用电平页目标。整曲峰值余量或响度衰减开启时仅在卷积后检查双耳 PCM 的估算真峰值，不提前按干声峰值衰减，替代 Apple 图的保守声源余量；分别记录干声、后级静态衰减、最大动态衰减与最终 PCM 测量。
- 外部输入保留 Wiener/PCA/因果协方差选择，禁用需要未来帧的精修；应用草稿不应在背后启动原曲库。时钟补偿来自 ASRC 缓冲反馈。
- 静态峰值检查和响度对齐不同：前者限制渐进起播；后者允许先整曲测量再分块处理。界面与 PlaybackPlan 使用同一规则，起播开关位于概览且不适用时置灰。
- 旧 yawSign、erTone、erLevel 等死字段不再写出。旧高频 Side 开关和 mastering 按兼容规则迁移，避免重复定义。

## 3. 如何定位问题

1. 选择已知曲目，应用参数。先确认「播放诊断」中输入、转换器、实际采样率和成分分析。
2. 展开实际 PCM 与有效参数，比较前方与环境的抽样 RMS，确认非有限抽样数为 0；注意声像与音质不能由 RMS 单独判断。
3. 比对「空间音频」中的几何图、M/S 有效分频和房间曲线。若实际执行和选择不同，检查渲染器通知和准备时间线。
4. 复制实际链路诊断 JSON 记录有效参数、节点状态和错误。可用合成测量另行验证重建误差、耳间相关性、房间衰减。
5. 实时输入在独立页面查看采集、时钟、缓冲、重缓冲次数、处理算法和输出图。它不是整曲准备报告。

## 4. 验证和边界

`Scripts/package.sh --dmg` 构建后运行 17 组检查。包括 FIR 与采样率、曲库时钟、歌词、网页 DSP、预设、实时输入时钟/欠载模拟、头动方向、P/A 重建和对称性、FDN 与房间、M/S、空间导出以及实际 PCM 诊断。新增 `--pipeline-trace` 验证直通、实际 FIR 记录、三个 M/S 声源、有效分频、有限 JSON 序列化和 PHASE 路由切换。新增 `--review-153` 检查部分 JSON、旧 Monitor、默认参数、Apple 湿声及便携预设；WAV 导出测试覆盖自定义卷积后多个峰值目标。新增 --review-154 覆盖协方差实际路由、PHASE 方位、起播门槛及采集端配置快照；WAV 回归增加衰减型 BRIR 热源测试。使用合成 PCM，不需要私人曲库。

- PCM 峰值/RMS 为 worker 中的均匀抽样，不代表全曲真峰值或实时 VU 表；分块前缀未写完时不抽读整个缓冲。准备时间线是阶段事件的经过时间，并非每个线程的 CPU profile。
- Apple 内部 HRTF/Auto/PHASE、个性化滤波系数、物理 DAC 模拟信号不可直接读取。运行时记录已连接的系统节点、格式和回退。
- 当前构建环境没有可用的 Apple 空间混音组件，相关图实测被明确跳过。真实摄像头、耳机运动传感器、Process Tap 权限、BlackHole、Hog、设备热插拔、Apple HRTF/PHASE 实际播放、多曲切换仍需实机验收。
- UI 预览与报告不代替完整的端到端自动化覆盖。不能据此宣称所有参数组合无缺陷。

## 5. 整合基线

以 main 的 0.15.1（da513d8）为共同基线，保留本地 a7c89ec 预览与思维导图，合入 fix/settings-preview-0152（6577377）和 fix/settings-consistency-0.15.2（24bfb5c）。历史发布的提交由 main 或版本标签保留，不将旧快照逆向覆盖到当前工程。
