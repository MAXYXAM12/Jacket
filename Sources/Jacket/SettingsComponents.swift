import JacketCore
import SwiftUI

struct SettingsCard<Content: View>: View {
    var title: String?
    var subtitle: String?
    var systemImage: String?
    let content: Content

    init(_ title: String? = nil, subtitle: String? = nil, systemImage: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || systemImage != nil {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        if let systemImage {
                            Image(systemName: systemImage)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(JacketTheme.accent)
                        }
                        if let title {
                            Text(title)
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

enum SettingsCalloutTone {
    case info, warning, error, success

    var color: Color {
        switch self {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        case .success: return .green
        }
    }

    var icon: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }
}

struct SettingsCallout: View {
    let tone: SettingsCalloutTone
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: tone.icon)
                .font(.system(size: 13))
                .foregroundStyle(tone.color)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if actionTitle != nil || secondaryTitle != nil {
                    HStack(spacing: 8) {
                        if let actionTitle, let action {
                            Button(actionTitle, action: action)
                                .controlSize(.small)
                        }
                        if let secondaryTitle, let secondaryAction {
                            Button(secondaryTitle, action: secondaryAction)
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(11)
        .background(tone.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tone.color.opacity(0.24), lineWidth: 0.8)
        }
    }
}

func stageStateColor(_ state: SpatialDspStageState) -> Color {
    switch state {
    case .active: return .green
    case .partial: return .blue
    case .bypassed: return .secondary
    case .fallback, .unavailable: return .orange
    }
}

func stageStateLabel(_ state: SpatialDspStageState) -> String {
    switch state {
    case .active: return "生效中"
    case .partial: return "部分生效"
    case .bypassed: return "已旁路"
    case .fallback: return "回退或覆盖"
    case .unavailable: return "不可用"
    }
}

struct StageStatePill: View {
    let state: SpatialDspStageState

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(stageStateColor(state)).frame(width: 6, height: 6)
            Text(stageStateLabel(state))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(stageStateColor(state))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(stageStateColor(state).opacity(0.12), in: Capsule())
    }
}

struct ParamRowScaffold<Content: View>: View {
    let descriptor: SpatialParameterDescriptor
    var titleOverride: String? = nil
    var inactiveReason: String? = nil
    var extraNote: String? = nil
    var controlDisabled: Bool? = nil
    var inlineInHeader: Bool = false
    var highlighted: Bool = false
    var fixTitle: String? = nil
    var fixAction: (() -> Void)? = nil
    let content: Content

    @ViewState private var showInfo = false

    init(
        descriptor: SpatialParameterDescriptor,
        titleOverride: String? = nil,
        inactiveReason: String? = nil,
        extraNote: String? = nil,
        controlDisabled: Bool? = nil,
        inlineInHeader: Bool = false,
        highlighted: Bool = false,
        fixTitle: String? = nil,
        fixAction: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.descriptor = descriptor
        self.titleOverride = titleOverride
        self.inactiveReason = inactiveReason
        self.extraNote = extraNote
        self.controlDisabled = controlDisabled
        self.inlineInHeader = inlineInHeader
        self.highlighted = highlighted
        self.fixTitle = fixTitle
        self.fixAction = fixAction
        self.content = content()
    }

    private var hasReason: Bool {
        guard let inactiveReason else { return false }
        return !inactiveReason.isEmpty
    }

    private var isDisabled: Bool {
        controlDisabled ?? hasReason
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(titleOverride ?? descriptor.title)
                    .font(.system(size: 12.5, weight: .medium))
                if descriptor.isGlobalDSP {
                    Text("全局")
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                }
                Button {
                    showInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("查看技术字段名、作用与联动限制")
                .accessibilityLabel("参数说明 " + (titleOverride ?? descriptor.title))
                .popover(isPresented: $showInfo, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(titleOverride ?? descriptor.title)
                            .font(.headline)
                        Text(descriptor.technical)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text(descriptor.plainEffect)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        if !descriptor.interaction.isEmpty {
                            Divider()
                            Text("联动与限制")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(descriptor.interaction)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(width: 360, alignment: .leading)
                }
                Spacer(minLength: 8)
                if inlineInHeader {
                    content
                        .disabled(isDisabled)
                        .opacity(isDisabled ? 0.72 : 1)
                }
            }
            if !inlineInHeader {
                content
                    .disabled(isDisabled)
                    .opacity(isDisabled ? 0.72 : 1)
            }
            Text(descriptor.plainEffect)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let extraNote {
                Text(extraNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hasReason, let reason = inactiveReason {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label("未生效：" + reason, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let fixTitle, let fixAction {
                        Button(fixTitle, action: fixAction)
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            } else if let fixTitle, let fixAction {
                HStack {
                    Spacer()
                    Button(fixTitle, action: fixAction)
                        .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            highlighted ? JacketTheme.accent.opacity(0.12) : Color.primary.opacity(0.025),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? JacketTheme.accent : Color.clear, lineWidth: 1.5)
        }
        .help(descriptor.interaction.isEmpty ? descriptor.plainEffect : descriptor.interaction)
    }
}

struct DoubleParamRow: View {
    let descriptor: SpatialParameterDescriptor
    var titleOverride: String? = nil
    @Binding var value: Double
    var range: ClosedRange<Double>? = nil
    var step: Double = 0.01
    var unit: String? = nil
    var inactiveReason: String? = nil
    var extraNote: String? = nil
    var controlDisabled: Bool? = nil
    var highlighted: Bool = false
    var fixTitle: String? = nil
    var fixAction: (() -> Void)? = nil

    private var effectiveRange: ClosedRange<Double> {
        if let range { return range }
        let lo = descriptor.minValue ?? 0
        let hi = descriptor.maxValue ?? 1
        return lo < hi ? lo...hi : 0...1
    }

    private var digits: Int {
        if step >= 1 { return 0 }
        if step >= 0.1 { return 1 }
        if step >= 0.01 { return 2 }
        return 3
    }

    private var unitText: String {
        (unit ?? descriptor.unit).trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        ParamRowScaffold(
            descriptor: descriptor,
            titleOverride: titleOverride,
            inactiveReason: inactiveReason,
            extraNote: extraNote,
            controlDisabled: controlDisabled,
            highlighted: highlighted,
            fixTitle: fixTitle,
            fixAction: fixAction
        ) {
            HStack(spacing: 10) {
                Slider(value: $value, in: effectiveRange, step: step)
                    .labelsHidden()
                    .frame(minWidth: 100, maxWidth: .infinity)
                TextField(
                    descriptor.title,
                    value: $value,
                    format: .number.grouping(.never).precision(.fractionLength(0...digits))
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 74)
                if !unitText.isEmpty {
                    Text(unitText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)
                }
            }
        }
    }
}

struct ScoreDimensionBar: View {
    let label: String
    let value: Double
    var color: Color = JacketTheme.accent
    var caption: String? = nil

    private var clamped: Double { min(100, max(0, value)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(String(format: "%.1f", clamped))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, geo.size.width * clamped / 100))
                }
            }
            .frame(height: 8)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MiniScoreChip: View {
    let label: String
    let value: Double

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(String(format: "%.0f", min(100, max(0, value))))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(value >= 72 ? Color.green : (value >= 50 ? Color.primary : Color.orange))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
    }
}


struct LabeledSwitchRow: View {
    let title: String
    var caption: String? = nil
    @Binding var isOn: Bool
    var accentTint: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .fixedSize()
                .tint(accentTint ? JacketTheme.accent : nil)
        }
    }
}
