import AppKit
import JacketCore
import SwiftUI

// Command Line Tools does not ship SwiftUIMacros; this alias selects the State property wrapper.
typealias ViewState<Value> = SwiftUI.State<Value>

enum JacketTheme {
    static let defaultAccentHex = "#FA2D48"
    static let background = Color(nsColor: .windowBackgroundColor)
    static let panel = Color(nsColor: .controlBackgroundColor)
    static var accent: Color {
        let stored = UserDefaults.standard.string(forKey: "jacket.appearance.accentHex") ?? defaultAccentHex
        return color(hex: normalizedHex(stored) ?? defaultAccentHex)
    }
    static var accentWarm: Color { accent }
    static let secondaryText = Color.primary.opacity(0.56)
    static let tertiaryText = Color.primary.opacity(0.36)

    static func normalizedHex(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, value.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + value
    }

    static func color(hex: String) -> Color {
        let value = String((normalizedHex(hex) ?? defaultAccentHex).dropFirst())
        var rgb: UInt64 = 0
        Scanner(string: value).scanHexInt64(&rgb)
        return Color(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay {
                        shape.fill(
                            LinearGradient(
                                colors: [.white.opacity(0.095), .white.opacity(0.018), .black.opacity(0.045)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.30), .white.opacity(0.075), JacketTheme.accent.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.12))
                    .frame(height: 1)
                    .padding(.horizontal, cornerRadius)
                    .offset(y: 1)
            }
            .shadow(color: .black.opacity(0.24), radius: 20, y: 10)
    }
}

/// A static, low-cost background shared by the window and modal surfaces.
/// Materials above it provide the translucency; no private Liquid Glass API.
struct JacketBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ZStack {
            JacketTheme.background
            RadialGradient(
                colors: [colorScheme == .dark ? JacketTheme.accent.opacity(0.10) : .white.opacity(0.90), .clear],
                center: .topLeading, startRadius: 0, endRadius: 720
            )
        }
        .ignoresSafeArea()
    }
}

struct JacketGlassButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(isEnabled ? 0.88 : 0.32))
            .padding(.horizontal, compact ? 11 : 15)
            .frame(minHeight: compact ? 30 : 36)
            .background {
                if #available(macOS 26.0, *) {
                    Capsule()
                        .fill(prominent ? JacketTheme.accent.opacity(0.01) : Color.clear)
                        .glassEffect(
                            prominent ? .regular.tint(JacketTheme.accent).interactive() : .regular.interactive(),
                            in: Capsule()
                        )
                } else {
                    Capsule(style: .continuous)
                        .fill(prominent ? AnyShapeStyle(JacketTheme.accent) : AnyShapeStyle(.regularMaterial))
                        .overlay { Capsule().fill(.white.opacity(prominent ? 0 : (hovering ? 0.10 : 0.035))) }
                        .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.7) }
                }
            }
            .opacity(isEnabled ? 1 : 0.55)
            .brightness(pressed ? -0.08 : 0)
            .scaleEffect(pressed ? 0.96 : 1)
            .shadow(color: .black.opacity(hovering ? 0.25 : 0.12), radius: hovering ? 10 : 5, y: 3)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .animation(.easeOut(duration: 0.10), value: pressed)
            .onHover { hovering = $0 }
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }

    @ViewBuilder
    func jacketFloatingGlass(cornerRadius: CGFloat = 18) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.10), lineWidth: 0.7)
                }
                .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
        }
    }

    @ViewBuilder
    func jacketCircularGlass() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Circle())
        } else {
            background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.7) }
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        }
    }

    /// SwiftUI buttons keep the arrow cursor, and onHover + push/pop is
    /// overridden by AppKit's cursor management on the next mouse move.
    /// Registering a real NSView cursor rect is the mechanism AppKit honors.
    func handCursor() -> some View {
        overlay(
            CursorRectView(cursor: .pointingHand)
                .allowsHitTesting(false)
        )
    }
}

private struct CursorRectView: NSViewRepresentable {
    let cursor: NSCursor

    final class CursorView: NSView {
        var cursor: NSCursor = .pointingHand { didSet { window?.invalidateCursorRects(for: self) } }
        private var tracking: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.invalidateCursorRects(for: self)
        }

        override func mouseEntered(with event: NSEvent) {
            cursor.set()
        }

        override func mouseMoved(with event: NSEvent) {
            cursor.set()
        }

        override func mouseExited(with event: NSEvent) {
            NSCursor.arrow.set()
        }
    }

    func makeNSView(context: Context) -> CursorView {
        let view = CursorView()
        view.cursor = cursor
        return view
    }

    func updateNSView(_ nsView: CursorView, context: Context) {
        nsView.cursor = cursor
    }
}

/// Apple Music-style circular navigation control shared by detail pages.
struct DetailBackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .jacketCircularGlass()
                // 视觉圆仍为 34 pt，外围透明区域纳入 48 pt 点击范围。
                .padding(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
        .keyboardShortcut(.escape, modifiers: [])
        .help("\(title) · Esc")
        .accessibilityLabel(title)
    }
}

struct ArtworkView: View {
    let data: Data?
    let title: String
    var cornerRadius: CGFloat = 14

    private var palette: [Color] {
        let value = title.utf8.reduce(0) { ($0 &+ Int($1)) &* 31 }
        let palettes: [[Color]] = [
            [Color(red: 0.34, green: 0.20, blue: 0.58), Color(red: 0.95, green: 0.42, blue: 0.48)],
            [Color(red: 0.08, green: 0.38, blue: 0.52), Color(red: 0.30, green: 0.78, blue: 0.68)],
            [Color(red: 0.52, green: 0.20, blue: 0.30), Color(red: 0.98, green: 0.65, blue: 0.30)],
            [Color(red: 0.18, green: 0.24, blue: 0.52), Color(red: 0.58, green: 0.48, blue: 0.92)]
        ]
        return palettes[abs(value) % palettes.count]
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    if let data, let image = NSImage(data: data) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                        Circle()
                            .fill(.white.opacity(0.12))
                            .frame(width: 110, height: 110)
                            .blur(radius: 1)
                            .offset(x: 38, y: -34)
                        Image(systemName: "music.note")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(.white.opacity(0.88))
                            .shadow(radius: 8)
                    }
                }
            }
            .background(JacketTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.6)
            }
    }
}

struct MetricBlock: View {
    let label: String
    let value: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(JacketTheme.secondaryText)
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let remainder = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }
    return String(format: "%d:%02d", minutes, remainder)
}

func formatDecibels(_ value: Double, digits: Int = 1) -> String {
    guard value.isFinite else { return "−∞" }
    return String(format: "%.*f", digits, value)
}
