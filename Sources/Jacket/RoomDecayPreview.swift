import Foundation
import JacketCore
import SwiftUI

struct RoomDecayPreview: View {
    let settings: SpatialSettings
    @ViewState private var measurement: RoomDecayMeasurement?
    @ViewState private var measuring = false
    @ViewState private var measuredKey: Key?

    // Changes to the normalized decay shape (not dry/wet level or ER) trigger
    // a new probe. Send changes matter only when all active sends go to zero.
    private struct Key: Equatable {
        let preset: SpatialReverbPreset
        let rt60: Double
        let damping: Double
        let hasSend: Bool
    }
    private var key: Key {
        Key(preset: settings.erPreset, rt60: settings.lateRt60Seconds,
            damping: settings.lateDampingHz,
            hasSend: settings.sideReverbBlend > 0 ||
                (settings.layout == .msThree && settings.centerReverbBlend > 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let measurement, measuredKey == key {
                plot(measurement)
                Text("按当前草稿计算，包含晚混响阻尼；不含干声、早期反射、瞬态保护、HRTF 或硬件输出。参考采样率为 48 kHz。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !key.hasSend {
                Text("房间发送量为零，没有晚混响可绘制。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if measuring || measuredKey != key {
                ProgressView("计算晚混响衰减…").controlSize(.small)
            } else {
                Text("当前参数无法生成衰减曲线。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: key) {
            let input = settings
            let request = key
            if !request.hasSend {
                measurement = nil
                measuring = false
                measuredKey = request
                return
            }
            measuring = true
            // Collapse rapid edits before creating the analysis worker.
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            let work = Task.detached(priority: .utility) {
                SpatialRoomProcessor.measureLateDecay(settings: input)
            }
            let result = await withTaskCancellationHandler(operation: {
                await work.value
            }, onCancel: {
                work.cancel()
            })
            guard !Task.isCancelled else { return }
            measurement = result
            measuredKey = request
            measuring = false
        }
    }

    private func plot(_ m: RoomDecayMeasurement) -> some View {
        let end = max(0.01, m.seconds.last ?? 0)
        let fit = m.rt60FromT20.map { String(format: "T20 外推 RT60 %.2f s", $0) } ?? "T20 拟合不可靠"
        return ResponsePlot(
            title: "晚混响能量衰减 · 相对 dB",
            caption: String(format: "设计 RT60 %.2f s · %@", m.designRT60, fit),
            spec: PlotSpec(
                xs: m.seconds, ys: m.energyDb, xRange: 0...end, yRange: -70...0,
                xTicks: [0.0, 0.25, 0.5, 0.75, 0.98].map { $0 * end },
                yTicks: [-60, -40, -25, -5], vMarks: [],
                hMarks: [(-60, JacketTheme.accentWarm.opacity(0.65))], shading: [],
                color: JacketTheme.accent,
                xLabel: { String(format: "%.2f s", $0) },
                yLabel: { String(format: "%.0f", $0) }
            )
        )
        .accessibilityLabel("晚混响能量衰减，" + fit)
    }
}
