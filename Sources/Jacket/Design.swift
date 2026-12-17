import AppKit
import JacketCore
import SwiftUI

// Command Line Tools does not ship SwiftUIMacros; this alias selects the State property wrapper.
typealias ViewState<Value> = SwiftUI.State<Value>

enum JacketTheme {
    static let background = Color(red: 0.035, green: 0.041, blue: 0.065)
    static let panel = Color(red: 0.07, green: 0.075, blue: 0.11)
    static let accent = Color(red: 0.76, green: 0.60, blue: 1.0)
    static let accentWarm = Color(red: 1.0, green: 0.60, blue: 0.42)
    static let secondaryText = Color.white.opacity(0.56)
    static let tertiaryText = Color.white.opacity(0.34)
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
            }
            .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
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

/// Shared navigation control for detail pages. The hit area is deliberately
/// much larger than the glyphs: the whole 180×36 capsule reacts to hover and
/// returns, so the user does not have to aim at the two Chinese characters.
struct DetailBackButton: View {
    let title: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(hovering ? JacketTheme.accent : JacketTheme.secondaryText)
            .padding(.horizontal, 14)
            .frame(width: 180, height: 36, alignment: .leading)
            .background {
                if hovering {
                    Capsule()
                        .fill(JacketTheme.accent.opacity(0.12))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
        .frame(width: 180, height: 36, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("返回")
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
    var tint: Color = .white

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
