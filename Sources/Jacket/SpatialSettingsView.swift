import JacketCore
import SwiftUI

/// 侧栏「设置 → 高级」：头追空间音频的全部参数（大部分是可直接输入的数值框）。
struct SpatialSettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    var snapshotHeight: CGFloat? = 1500
    @ViewState private var actionMessage: String?

    private func binding<T>(_ keyPath: WritableKeyPath<SpatialSettings, T>) -> Binding<T> {
        Binding(
            get: { player.spatialSettings[keyPath: keyPath] },
            set: { newValue in player.updateSpatialSettings { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func numberBinding(_ keyPath: WritableKeyPath<SpatialSettings, Double>) -> Binding<Double> {
        Binding(
            get: { player.spatialSettings[keyPath: keyPath] },
            set: { value in player.updateSpatialSettings { $0[keyPath: keyPath] = value } }
        )
    }

    var body: some View {
        Form {
            statusSection
            layoutSection
            if [.speakerNatural, .crossfeed].contains(player.spatialSettings.layout) { naturalSection }
            geometrySection
            if player.spatialSettings.layout == .msThree { bandsSection }
            if ![.crossfeed, .stereoMonitor, .adaptive].contains(player.spatialSettings.layout) { reverbSection }
            if player.spatialSettings.layout.usesHeadTracking {
                trackingSection
                manualSection
            }
            resetSection
        }
        .formStyle(.grouped)
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
    }

    // MARK: - 顶部状态

    private var statusSection: some View {
        Section {
            Toggle("启用空间音频", isOn: binding(\.enabled))

            HStack(alignment: .top, spacing: 10) {
                Text("实时状态")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
                Spacer(minLength: 12)
                Text(player.spatialStatusText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }

            HStack(alignment: .top, spacing: 10) {
                Text("链路")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
                Spacer(minLength: 12)
                Text(player.spatialRenderSummary)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .multilineTextAlignment(.trailing)
            }

            HStack(spacing: 10) {
                Text("摄像头权限：\(player.spatialCameraAuthorizationText)")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
                Spacer(minLength: 8)
                Button("请求摄像头权限") {
                    player.requestSpatialCameraPermission()
                    actionMessage = "已请求摄像头权限（首次会弹出系统授权框）"
                }
                .disabled(player.spatialSettings.trackerSource != .visionCamera)
                Button("打开摄像头设置") {
                    player.openCameraPrivacySettings()
                }
            }

            if let error = player.errorMessage {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.accentWarm)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Button("校准正前方") {
                    let ok = player.calibrateSpatialCenter()
                    actionMessage = ok ? "已把当前头位校准为 0°" : "校准失败：当前没有检测到脸 / 头戴设备"
                }
                Button("重置 listener / 校准") {
                    player.resetSpatialListener()
                    actionMessage = "已重置 listener 与校准基线"
                }
                Spacer()
                if let actionMessage {
                    Text(actionMessage)
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .lineLimit(1)
                }
            }
        } header: {
            Label("空间音频", systemImage: "headphones")
        } footer: {
            Text("布局、声道滤波、Crossfeed、ER／Late 改变后会重新准备当前曲目；几何、距离和头追参数实时生效。自定义房间处理会增加整曲准备时间。空间音频与位精确直通互斥；首次开启摄像头追踪需要系统授权。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 布局

    private var layoutSection: some View {
        Section {
            Picker("空间布局", selection: binding(\.layout)) {
                ForEach(SpatialLayout.allCases) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            .pickerStyle(.menu)

            Text(player.spatialSettings.layout.detail)
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)

            if player.spatialSettings.layout == .adaptive {
                numberRow("环境床分量", "0 = 保留双前方点源；1 = 最大环境分解", \.adaptiveAmbientBlend)
                Slider(value: numberBinding(\.adaptiveAmbientBlend), in: 0...1)
            }
            if [.msThree, .directStereo, .stereoMonitor, .adaptive].contains(player.spatialSettings.layout) {
                numberRow("侧声道方位角（°）", "侧音箱离正前的角度，45°–65° 为甜点", \.sideAzimuthDeg, unit: "°", digits: 1)
                Slider(value: numberBinding(\.sideAzimuthDeg), in: 0...90)
            }
        } header: {
            Label("声场布局", systemImage: "dot.radiowaves.left.and.right")
        } footer: {
            Text("M/S 三路：M=(L+R)/2 放正前 0°，S=(L−R)/2 放左 −方位角，−S 放右 +方位角；L/R 直放：左右声道各放 ±方位角；环境床：原立体声作为整体随头旋转。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 几何与增益

    private var geometrySection: some View {
        Group {
            if ![.ambienceBed, .crossfeed].contains(player.spatialSettings.layout) {
                Section {
                    if player.spatialSettings.layout == .msThree {
                        numberRow("中置增益（M 路）", "独立中置电平", \.centerGain)
                        numberRow("总体侧增益（S 路）", "在四段侧声道处理之后统一应用", \.sideGain)
                        numberRow("中置仰角", "米；略微抬高可减少头中感", \.centerElevationMeters, unit: "m")
                        numberRow("中置距离倍数", "相对半径（<1 更近）", \.centerDistanceFactor, unit: "×")
                    }
                    numberRow("侧声道仰角", "米", \.sideElevationMeters, unit: "m")
                    numberRow("声源半径", "米；各点声源到 listener 的基准距离", \.speakerRadiusMeters, unit: "m")
                    numberRow("侧声道距离倍数", "相对半径（>1 更远、更发散）", \.sideDistanceFactor, unit: "×")
                } header: {
                    Label("几何与电平", systemImage: "ruler")
                }
            }
        }
    }

    // MARK: - 自然音箱

    private var naturalSection: some View {
        Section {
            numberRow("Crossfeed 电平", "对侧低频延迟信号混入本侧；−12 dB 较温和", \.naturalCrossfeedDb, unit: "dB", digits: 1)
            numberRow("对侧延迟", "模拟音箱到远侧耳的额外传播时间", \.naturalDelayMs, unit: "ms", digits: 2)
            numberRow("Crossfeed 低通", "只让较低频率参与对侧混合", \.naturalCutoffHz, unit: "Hz", digits: 0)
        } header: {
            Label("自然音箱 Crossfeed", systemImage: "hifispeaker.2")
        } footer: {
            Text("独立 Crossfeed 不经过 HRTF，并补偿同相低频增益。旧版自然音箱保留原有 HRTF + Crossfeed 路径。参数修改后重新准备当前曲目。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    // MARK: - 分频段侧声道

    private var bandsSection: some View {
        Section {
            numberRow("低频 / 低中频分界", "默认 140 Hz", \.bassMonoHz, unit: "Hz", digits: 0)
            numberRow("低中频 / 高中频分界", "默认 1.8 kHz", \.sideMidCrossoverHz, unit: "Hz", digits: 0)
            numberRow("高中频 / 高频分界", "默认 5.5 kHz", \.hfSoftenFcHz, unit: "Hz", digits: 0)
            Toggle("低频侧声道归零", isOn: binding(\.bassMonoEnabled))
            if !player.spatialSettings.bassMonoEnabled {
                numberRow("低频侧增益", "低频段保留时可独立调整", \.sideLowGainDb, unit: "dB", digits: 1)
            }
            numberRow("低中频侧增益", "低频分界至中间分界", \.sideMidGainDb, unit: "dB", digits: 1)
            numberRow("高中频侧增益", "中间分界至高频分界", \.sideUpperMidGainDb, unit: "dB", digits: 1)
            numberRow("高频侧增益", "包含原高频柔化，仅应用一次；默认 −8 dB", \.sideHighGainDb, unit: "dB", digits: 1)
        } header: {
            Label("四段侧声道控制", systemImage: "slider.horizontal.3")
        } footer: {
            Text("零相位低通与残差构成四个互补频段，可分别调整低频稳定性、人声宽度、存在感与空气感。总体侧增益在四段合成之后应用；仅 M/S 三路生效。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    // MARK: - 早期反射与晚混响

    private var reverbSection: some View {
        Section {
            Toggle("启用早期反射与晚混响", isOn: binding(\.erEnabled))
            Picker("房间尺度", selection: binding(\.erPreset)) {
                ForEach(SpatialReverbPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.menu)
            numberRow("首组反射延迟", "三组短反射的基础间距，房间预设会调整尺度", \.earlyDelayMs, unit: "ms", digits: 1)
            numberRow("早期反射电平", "提供空间边界感，过高会削弱清晰度", \.earlyLevelDb, unit: "dB", digits: 1)
            numberRow("Late RT60", "晚混响衰减 60 dB 的基础时间", \.lateRt60Seconds, unit: "s", digits: 2)
            numberRow("晚混响电平", "独立控制反射后的持续尾部", \.lateLevelDb, unit: "dB", digits: 1)
            numberRow("晚混响高频阻尼", "较低频率会让暗色尾部衰减更自然", \.lateDampingHz, unit: "Hz", digits: 0)
            numberRow("瞬态保护", "0 = 关闭；1 = 起音时最大限度降低湿声发送", \.transientProtection)
            if player.spatialSettings.layout == .msThree {
                numberRow("中置源发送量", "0 = 中置完全干声（瞬态清晰）", \.centerReverbBlend)
                numberRow("侧声道发送量", "越大两侧越有空间感", \.sideReverbBlend)
            } else {
                numberRow("声源发送量", "统一控制两路或环境床的房间发送", \.sideReverbBlend)
            }
        } header: {
            Label("早期反射与晚混响", systemImage: "aqi.medium")
        } footer: {
            Text("ER 由三组离散短反射生成，Late 使用带高频阻尼的反馈梳状与全通网络。瞬态保护只降低起音进入房间网络的电平，不削减干声，也不截断已有尾部。处理后进入 HRTF，环境节点内置混响保持关闭。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 头追

    private var trackingSection: some View {
        Section {
            Toggle("启用头追", isOn: binding(\.trackingEnabled))
            Picker("姿态来源", selection: binding(\.trackerSource)) {
                ForEach(SpatialTrackerSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.menu)

            numberRow("灵敏度", "放大原始角度（0.2×–3×）", \.sensitivity, unit: "×")
            numberRow("最大偏航角", "listener yaw 会被钳到的上限（5°–120°）", \.maxYawDeg, unit: "°", digits: 0)
            numberRow("listener 平滑系数", "每帧 EMA 系数（0 = 冻结，1 = 不额外平滑）", \.smoothing)
            Toggle("翻转 yaw", isOn: Binding(
                get: { player.spatialSettings.yawSign < 0 },
                set: { newValue in player.updateSpatialSettings { s in s.yawSign = newValue ? -1 : 1 } }
            ))
            Toggle("翻转 pitch", isOn: Binding(
                get: { player.spatialSettings.pitchSign < 0 },
                set: { newValue in player.updateSpatialSettings { s in s.pitchSign = newValue ? -1 : 1 } }
            ))
            Toggle("翻转 roll", isOn: Binding(
                get: { player.spatialSettings.rollSign < 0 },
                set: { newValue in player.updateSpatialSettings { s in s.rollSign = newValue ? -1 : 1 } }
            ))
            numberRow("One-Euro 最小截止", "Hz；越小越稳、越慢", \.oneEuroMinCutoff, unit: "Hz")
            numberRow("One-Euro β", "速度自适应系数；越大快转越跟手", \.oneEuroBeta)
            numberRow("One-Euro 导数截止", "Hz", \.oneEuroDerivativeCutoff, unit: "Hz")
        } header: {
            Label("头动追踪", systemImage: "faceid")
        } footer: {
            Text("摄像头：Vision 人脸关键点，鼻尖相对双眼中点偏移 ∝ sin(yaw)，One-Euro 滤波后乘灵敏度并限幅。AirPods：CoreMotion CMHeadphoneMotionManager，头戴姿态相对校零点。摄像头权限需在 系统设置 → 隐私与安全性 → 摄像头 放行 Jacket。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 手动监听

    private var manualSection: some View {
        Section {
            Toggle("手动 listener yaw（旁路摄像头/头追）", isOn: binding(\.manualYawEnabled))
            numberRow("手动 yaw 角度", "直接写入 listener 的 yaw（度），用于验证声场移动", \.manualYawDeg, unit: "°", digits: 0)
            Slider(value: numberBinding(\.manualYawDeg), in: -120...120)
        } header: {
            Label("手动测试", systemImage: "slider.horizontal.below.rectangle")
        }
    }

    // MARK: - 恢复默认

    private var resetSection: some View {
        Section {
            HStack {
                Button("恢复默认空间音频参数") {
                    player.spatialSettings = SpatialSettings()
                    actionMessage = "已恢复默认参数"
                }
                Spacer()
            }
            Text("默认：M/S 三路 · 55° · 四段分界 140 Hz / 1.8 kHz / 5.5 kHz · 低频侧归零、高频侧 −8 dB · ER 16 ms / −18 dB · Late RT60 0.8 s / −22 dB · 瞬态保护 0.5。自然音箱默认 ±32°、Crossfeed −12 dB / 0.28 ms / 1.8 kHz。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 数值行

    private func numberRow(
        _ title: String,
        _ note: String? = nil,
        _ keyPath: WritableKeyPath<SpatialSettings, Double>,
        unit: String = "",
        digits: Int = 2
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                if let note {
                    Text(note)
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 4) {
                TextField(
                    "",
                    value: numberBinding(keyPath),
                    format: .number.precision(.fractionLength(0...digits))
                )
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 86)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .frame(width: 28, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
