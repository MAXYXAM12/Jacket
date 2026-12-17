import JacketCore
import SwiftUI

/// 侧栏「设置 → 高级」：头追空间音频的全部参数（大部分是可直接输入的数值框）。
struct SpatialSettingsView: View {
    @EnvironmentObject private var player: AudioPlayer
    var snapshotHeight: CGFloat? = 900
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
            geometrySection
            hfSection
            reverbSection
            trackingSection
            manualSection
            resetSection
        }
        .formStyle(.grouped)
        .frame(width: 640, height: snapshotHeight)
        .tint(JacketTheme.accent)
    }

    // MARK: - 顶部状态

    private var statusSection: some View {
        Section {
            Toggle("启用头追空间音频（M/S + HRTF）", isOn: binding(\.enabled))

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
            Text("开关、布局、侧增益、高频侧柔化改变后会重新准备当前曲目（解码→升频→拆分），其余参数实时生效。空间音频与位精确直通互斥；输出经 AUHAL 独占到耳机口。首次开启摄像头追踪会弹系统授权框；若之前拒绝过，系统不会再弹，请点“打开摄像头设置”在 隐私与安全性 → 摄像头 中勾选 Jacket，并完全退出重开 App。")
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

            numberRow("侧声道方位角（°）", "侧音箱离正前的角度，45°–65° 为甜点", \.sideAzimuthDeg, unit: "°", digits: 1)
            Slider(value: numberBinding(\.sideAzimuthDeg), in: 0...90)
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
        Section {
            numberRow("中置增益（M 路）", "1.0 = 原始中置电平；改变后重载当前曲目", \.centerGain)
            numberRow("侧声道增益（S 路）", ">1 更宽；改变后重载当前曲目", \.sideGain)
            numberRow("中置仰角", "米；略微抬高可减少头中感", \.centerElevationMeters, unit: "m")
            numberRow("侧声道仰角", "米", \.sideElevationMeters, unit: "m")
            numberRow("声源半径", "米；三路到 listener 的基准距离", \.speakerRadiusMeters, unit: "m")
            numberRow("中置距离倍数", "相对半径（<1 更近）", \.centerDistanceFactor, unit: "×")
            numberRow("侧声道距离倍数", "相对半径（>1 更远、更发散）", \.sideDistanceFactor, unit: "×")
        } header: {
            Label("几何与电平", systemImage: "ruler")
        }
    }

    // MARK: - 高频侧柔化

    private var hfSection: some View {
        Section {
            Toggle("高频侧声道柔化（零相位高频搁架）", isOn: binding(\.hfSoftenEnabled))
            numberRow("截止频率", "高于此频率的侧声道被衰减（默认 5500 Hz）", \.hfSoftenFcHz, unit: "Hz", digits: 0)
            numberRow("高频衰减量", "负值，例如 −5 dB（默认）", \.hfSoftenDb, unit: "dB", digits: 1)
        } header: {
            Label("高频瞬态", systemImage: "waveform")
        } footer: {
            Text("电子乐强瞬态发毛主要来自 S 路 ×1.35 经 ±方位角 HRTF 后的多副本。对 S 做正反向各半量的高频搁架（幅度平方、相位为零），低中频宽度不变；修改后重载当前曲目。仅 M/S 三路布局生效。")
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 空间混响 ER

    private var reverbSection: some View {
        Section {
            Toggle("启用环境混响 / 早期反射", isOn: binding(\.erEnabled))
            Picker("工厂预设", selection: binding(\.erPreset)) {
                ForEach(SpatialReverbPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.menu)
            numberRow("混响电平", "−40 … +40 dB", \.erLevelDb, unit: "dB", digits: 1)
            Toggle("混响高频搁架滤波", isOn: binding(\.erToneEnabled))
            numberRow("滤波频率", "混响尾部的高频搁架转折点", \.erToneFrequencyHz, unit: "Hz", digits: 0)
            numberRow("滤波增益", "压一点高频让混响更自然", \.erToneGainDb, unit: "dB", digits: 1)
            numberRow("中置源的混响混合", "0 = 中置完全干声（瞬态清晰）", \.centerReverbBlend)
            numberRow("侧声道的混响混合", "越大两侧越有空间感", \.sideReverbBlend)
        } header: {
            Label("环境混响（ER）", systemImage: "aqi.medium")
        } footer: {
            Text("混响由 AVAudioEnvironmentNode 内置 reverb 渲染（非烘进波形），随 listener 姿态实时变化；按声源分别设置 reverbBlend 可让中置保持干净、侧向获得空气感。")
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
            Text("默认：M/S 三路 · 侧音箱 55° · 中置 0.95 / 侧 1.35 · 高频侧柔化开（5.5 kHz 以上 −5 dB）· 环境混响 mediumRoom −12 dB · 中置混响混合 0.08 / 侧向 0.30 · 灵敏度 1.0 · 平滑 0.20 · yaw 已翻转（前置摄像头约定）。")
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
