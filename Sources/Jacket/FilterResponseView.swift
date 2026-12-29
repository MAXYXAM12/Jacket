import JacketCore
import SwiftUI

/// Response plots computed from the *actual* polyphase coefficients used by
/// the player — not from a re-created "equivalent" filter.
struct FilterResponseView: View, Equatable {
    let measurement: FilterResponseMeasurement
    let spec: FilterDesignSpec

    private var nyquist: Double { measurement.frequenciesHz.last ?? 44_100 }
    private var passEdge: Double { measurement.passbandEdgeHz }
    private var stopEdge: Double { measurement.stopbandEdgeHz }

    private var hasTargets: Bool { spec.interpolation == .polyphaseSinc }
    private var hasPassbandTarget: Bool { hasTargets && !spec.designMethod.locksPassbandRipple }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 12
            ) {
                magnitudePlot
                passbandPlot
                groupDelayPlot
                impulsePlot
            }
            Text("脉冲按播放顺序绘制。T60 为主峰两侧最后达到相对 −60 dB 的时间距离。内核群延迟不含播放器的时间对齐。")
                .font(.system(size: 8))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    // MARK: - 幅频（全频段）

    private var magnitudePlot: some View {
        let freqs = measurement.frequenciesHz
        let mags = measurement.magnitudeDb
        let worst = measurement.worstStopbandDb
        return ResponsePlot(
            title: "幅频响应 · 全频段",
            caption: hasTargets ? String(format: "阻带最差 %.1f dB · 目标 %.0f dB",
                worst, -spec.stopbandAttenuationDb) : String(format: "参考阻带最差 %.1f dB", worst),
            spec: PlotSpec(
                xs: freqs,
                ys: mags,
                xRange: 0...nyquist,
                yRange: -200...5,
                xTicks: tickValues(0, nyquist, step: 10_000),
                yTicks: [-180, -120, -60, 0],
                vMarks: [
                    (passEdge, JacketTheme.accent),
                    (stopEdge, JacketTheme.accentWarm)
                ],
                hMarks: hasTargets ? [(-spec.stopbandAttenuationDb, JacketTheme.accentWarm.opacity(0.5))] : [],
                shading: [
                    (passEdge...max(passEdge, stopEdge), JacketTheme.accent.opacity(0.05)),
                    (max(passEdge, stopEdge)...nyquist, JacketTheme.accentWarm.opacity(0.05))
                ],
                color: JacketTheme.accent,
                xLabel: frequencyLabel,
                yLabel: { String(format: "%.0f", $0) }
            )
        )
    }

    // MARK: - 通带放大

    private var passbandPlot: some View {
        let limit = passEdge * 1.15
        let indices = measurement.frequenciesHz.indices.filter {
            measurement.frequenciesHz[$0] <= limit
        }
        let span = max(0.02, hasTargets ? min(0.6, measurement.passbandMaxDeviationDb * 3.2) : measurement.passbandMaxDeviationDb * 1.2)
        return ResponsePlot(
            title: "通带放大 · 0–\(frequencyLabel(limit))",
            caption: hasPassbandTarget ? String(format: "最大偏差 %.5f dB · 峰峰 %.5f dB · 目标 ≤ %.3f dB",
                            measurement.passbandMaxDeviationDb,
                            measurement.passbandPeakToPeakDb,
                            spec.passbandRippleDb) : String(format: "参考最大偏差 %.3f dB · 峰峰 %.3f dB", measurement.passbandMaxDeviationDb, measurement.passbandPeakToPeakDb),
            spec: PlotSpec(
                xs: indices.map { measurement.frequenciesHz[$0] },
                ys: indices.map { measurement.magnitudeDb[$0] },
                xRange: 0...limit,
                yRange: -span...span,
                xTicks: tickValues(0, limit, step: 5_000),
                yTicks: [-span, 0, span],
                vMarks: [(passEdge, JacketTheme.accent)],
                hMarks: [(0, Color.white.opacity(0.20))] + (hasPassbandTarget ? [
                    (spec.passbandRippleDb, JacketTheme.accentWarm.opacity(0.35)),
                    (-spec.passbandRippleDb, JacketTheme.accentWarm.opacity(0.35))
                ] : []),
                shading: [],
                color: JacketTheme.accentWarm,
                xLabel: frequencyLabel,
                yLabel: { abs($0) < 5e-7 ? "0.000" : String(format: "%+.3f", $0) }
            )
        )
    }

    // MARK: - 群延迟

    private var groupDelayPlot: some View {
        let cap = max(0.05, (measurement.groupDelayMs.max() ?? 0) * 1.1)
        let atOne = measurement.groupDelayMs(at: 1_000)
        let high = min(passEdge, 17_000)
        let upperDelay = measurement.groupDelayMs(at: high)
        return ResponsePlot(
            title: "群延迟 · 0–\(frequencyLabel(passEdge))",
            caption: String(format: "1 kHz %.2f ms · %.1f kHz %.2f ms", atOne, high / 1000, upperDelay),
            spec: PlotSpec(
                xs: measurement.frequenciesHz,
                ys: measurement.groupDelayMs,
                xRange: 0...max(1_000, passEdge),
                yRange: 0...cap,
                xTicks: tickValues(0, passEdge, step: 5_000),
                yTicks: [0, cap / 2, cap],
                vMarks: [(passEdge, JacketTheme.accent)],
                hMarks: [(atOne, Color.white.opacity(0.16))],
                shading: [],
                color: Color(red: 0.46, green: 0.84, blue: 0.74),
                xLabel: frequencyLabel,
                yLabel: { value in
                    if cap < 0.5 { return String(format: "%.3f", value) }
                    if cap < 5 { return String(format: "%.2f", value) }
                    return String(format: "%.0f", value)
                }
            )
        )
    }

    // MARK: - 冲激响应

    private var impulsePlot: some View {
        let impulse = measurement.impulse
        let peakIndex = impulse.indices.max(by: { abs(impulse[$0]) < abs(impulse[$1]) }) ?? 0
        let total = impulse.reduce(0.0) { $0 + $1 * $1 }
        let before = impulse.prefix(peakIndex).reduce(0.0) { $0 + $1 * $1 }
        let ratio = total > 0 ? before / total : 0
        let first = impulse.firstIndex { abs($0) >= 0.001 } ?? peakIndex
        let last = impulse.lastIndex { abs($0) >= 0.001 } ?? peakIndex
        let ms = 500 / max(1, nyquist)
        let xs = impulse.indices.map(Double.init)
        return ResponsePlot(
            title: "冲激响应 · 播放顺序",
            caption: String(format: "前/后 T60 %.2f / %.2f ms · 峰前能量 %.1f%%", Double(peakIndex - first) * ms, Double(last - peakIndex) * ms, ratio * 100),
            spec: PlotSpec(
                xs: xs,
                ys: impulse,
                xRange: 0...Double(max(1, impulse.count - 1)),
                yRange: -1.05...1.05,
                xTicks: [0, Double(impulse.count / 2), Double(max(1, impulse.count - 1))],
                yTicks: [-1, 0, 1],
                vMarks: [(Double(peakIndex), JacketTheme.accentWarm)],
                hMarks: [(0, Color.white.opacity(0.16))],
                shading: [(0...Double(max(1, peakIndex)), JacketTheme.accentWarm.opacity(0.05))],
                color: Color(red: 0.98, green: 0.78, blue: 0.42),
                xLabel: { String(format: "%.0f", $0) },
                yLabel: { String(format: "%+.1f", $0) }
            )
        )
    }

    // MARK: - 辅助

    private func frequencyLabel(_ value: Double) -> String {
        if value >= 1_000 {
            let khz = value / 1_000
            return khz >= 10
                ? String(format: "%.0fk", khz)
                : String(format: "%.1fk", khz)
        }
        return String(format: "%.0f", value)
    }

    private func tickValues(_ lower: Double, _ upper: Double, step: Double) -> [Double] {
        guard upper > lower else { return [lower] }
        var ticks: [Double] = []
        var value = lower
        while value <= upper + 1 {
            ticks.append(value)
            value += step
        }
        if let last = ticks.last, upper - last > step * 0.35 {
            ticks.append(upper)
        }
        return ticks
    }
}

// MARK: - 通用绘图

struct PlotSpec {
    let xs: [Double]
    let ys: [Double]
    let xRange: ClosedRange<Double>
    let yRange: ClosedRange<Double>
    let xTicks: [Double]
    let yTicks: [Double]
    let vMarks: [(Double, Color)]
    let hMarks: [(Double, Color)]
    let shading: [(ClosedRange<Double>, Color)]
    let color: Color
    let xLabel: (Double) -> String
    let yLabel: (Double) -> String
    var pointsOnly = false
    var stems = false
}

struct ResponsePlot: View {
    let title: String
    let caption: String
    let spec: PlotSpec

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(JacketTheme.secondaryText)
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(height: 94)
            Text(caption)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let left: CGFloat = 30
        let right: CGFloat = 6
        let top: CGFloat = 6
        let bottom: CGFloat = 12
        let rect = CGRect(
            x: left,
            y: top,
            width: max(1, size.width - left - right),
            height: max(1, size.height - top - bottom)
        )
        let background = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7)
        context.fill(background, with: .color(.white.opacity(0.04)))
        context.stroke(background, with: .color(.white.opacity(0.06)), lineWidth: 0.5)

        let xSpan = max(1e-9, spec.xRange.upperBound - spec.xRange.lowerBound)
        let ySpan = max(1e-9, spec.yRange.upperBound - spec.yRange.lowerBound)
        func px(_ x: Double) -> CGFloat {
            rect.minX + rect.width * CGFloat((min(max(x, spec.xRange.lowerBound), spec.xRange.upperBound) - spec.xRange.lowerBound) / xSpan)
        }
        func py(_ y: Double) -> CGFloat {
            rect.maxY - rect.height * CGFloat((min(max(y, spec.yRange.lowerBound), spec.yRange.upperBound) - spec.yRange.lowerBound) / ySpan)
        }

        for shade in spec.shading {
            let lower = max(shade.0.lowerBound, spec.xRange.lowerBound)
            let upper = min(shade.0.upperBound, spec.xRange.upperBound)
            guard upper > lower else { continue }
            let box = CGRect(x: px(lower), y: rect.minY, width: px(upper) - px(lower), height: rect.height)
            context.fill(Path(box), with: .color(shade.1))
        }

        for tick in spec.yTicks {
            let y = py(tick)
            var line = Path()
            line.move(to: CGPoint(x: rect.minX, y: y))
            line.addLine(to: CGPoint(x: rect.maxX, y: y))
            context.stroke(line, with: .color(.white.opacity(0.06)), lineWidth: 0.5)
            context.draw(
                Text(spec.yLabel(tick))
                    .font(.system(size: 7.5, design: .monospaced))
                    .foregroundColor(JacketTheme.tertiaryText),
                at: CGPoint(x: rect.minX - 4, y: y),
                anchor: .trailing
            )
        }

        for tick in spec.xTicks {
            let x = px(tick)
            var line = Path()
            line.move(to: CGPoint(x: x, y: rect.minY))
            line.addLine(to: CGPoint(x: x, y: rect.maxY))
            context.stroke(line, with: .color(.white.opacity(0.05)), lineWidth: 0.5)
            context.draw(
                Text(spec.xLabel(tick))
                    .font(.system(size: 7.5, design: .monospaced))
                    .foregroundColor(JacketTheme.tertiaryText),
                at: CGPoint(x: x, y: rect.maxY + 2),
                anchor: .top
            )
        }

        for mark in spec.hMarks {
            let y = py(mark.0)
            var line = Path()
            line.move(to: CGPoint(x: rect.minX, y: y))
            line.addLine(to: CGPoint(x: rect.maxX, y: y))
            context.stroke(
                line,
                with: .color(mark.1),
                style: StrokeStyle(lineWidth: 0.6, dash: [3, 3])
            )
        }

        for mark in spec.vMarks {
            let x = px(mark.0)
            var line = Path()
            line.move(to: CGPoint(x: x, y: rect.minY))
            line.addLine(to: CGPoint(x: x, y: rect.maxY))
            context.stroke(
                line,
                with: .color(mark.1.opacity(0.6)),
                style: StrokeStyle(lineWidth: 0.6, dash: [3, 3])
            )
        }

        guard spec.xs.count == spec.ys.count, !spec.xs.isEmpty else { return }
        var curve = Path()
        var connected = false
        for index in spec.xs.indices {
            guard spec.xs[index].isFinite, spec.ys[index].isFinite else { connected = false; continue }
            let point = CGPoint(x: px(spec.xs[index]), y: py(spec.ys[index]))
            if spec.stems {
                curve.move(to: CGPoint(x: point.x, y: rect.maxY))
                curve.addLine(to: point)
            } else if !spec.pointsOnly {
                if connected { curve.addLine(to: point) } else { curve.move(to: point) }
                connected = true
            }
            if spec.pointsOnly || spec.stems {
                context.fill(Path(ellipseIn: CGRect(x: point.x-2, y: point.y-2, width: 4, height: 4)), with: .color(spec.color))
            }
        }
        context.stroke(
            curve,
            with: .color(spec.color),
            style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
        )
    }
}
