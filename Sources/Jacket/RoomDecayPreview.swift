import Foundation
import JacketCore
import SwiftUI

struct RoomDecayPreview: View, Equatable {
    static func == (lhs: RoomDecayPreview, rhs: RoomDecayPreview) -> Bool { lhs.settings == rhs.settings }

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
        let fdn:Bool
        let hasSend: Bool
    }
    private var key: Key {
        Key(preset: settings.erPreset, rt60: settings.lateRt60Seconds,
            damping: settings.lateDampingHz,fdn:SpatialPrepConfig(settings:settings).fdnEnabled,
            hasSend: (settings.usesCalibratedRoom ? settings.next.lateEnabled : settings.sideReverbBlend > 0) ||
                (settings.layout == .msThree && settings.centerReverbBlend > 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let measurement, measuredKey == key {
                RoomDecayCharts(measurement: measurement)
                Text("T20/T30 均为外推 RT60。按当前草稿模拟 48 kHz 晚混响网络，未经过干声、早期反射、瞬态保护、HRTF 或硬件输出。曲目结束处的实际混响尾音可能被截断。")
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

}

struct RoomDecayCharts: View {
    let measurement: RoomDecayMeasurement
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            plot(measurement)
            bandPlot(measurement)
            if let tail = measurement.directionalTail {
                DisclosureGroup("八方向晚混响 · HRTF 前") {
                    let values = tail.directions.map {
                        String(format: "%+.0f° %.1f%%", $0.azimuthDegrees, 100 * $0.energyFraction)
                    }
                    let balance = tail.leftRightBalanceDB.map { String(format: "%+.2f dB", $0) } ?? "—"
                    let correlation = tail.meanAbsolutePairCorrelation.map { String(format: "%.3f", $0) } ?? "—"
                    let occupancy = tail.earlyOccupancy.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
                    Text(values.joined(separator: " · "))
                    Text("左右送声能量差 " + balance + " · 成对平均 |r| " + correlation)
                    Text("起声后 80 ms 非稀疏样本占比 " + occupancy + "（幅度 > 相对峰值 −60 dB）")
                    Text("固定单位左输入。方向送声不等同于左右耳，数值用于诊断，不代表听感优劣。")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func plot(_ m: RoomDecayMeasurement) -> some View {
        let end = max(0.01, m.seconds.last ?? 0)
        let fit = m.rt60FromT20.map { String(format: "T20 %.2f s", $0) } ?? "T20 未测得"
        let fit30 = m.rt60FromT30.map { String(format: "T30 %.2f s", $0) } ?? "T30 未测得"
        return ResponsePlot(
            title: "晚混响网络 · 双耳渲染前 · 相对能量 dB",
            caption: String(format: "设计 %.2f s · %@ · %@", m.designRT60, fit, fit30),
            spec: PlotSpec(
                xs: m.seconds, ys: m.energyDb, xRange: 0...end, yRange: -70...0,
                xTicks: [0.0, 0.25, 0.5, 0.75, 0.92].map { $0 * end },
                yTicks: [-60, -40, -25, -5], vMarks: [],
                hMarks: [(-60, JacketTheme.accentWarm.opacity(0.65))], shading: [],
                color: JacketTheme.accent,
                xLabel: { String(format: "%.2f s", $0) },
                yLabel: { String(format: "%.0f", $0) }
            )
        )
        .accessibilityLabel("晚混响能量衰减，" + fit + "，" + fit30)
    }

    private func bandPlot(_ m: RoomDecayMeasurement) -> some View {
        let values = m.bands.map { $0.rt60FromT20 ?? .nan }
        let maxTime = max(m.designRT60, values.filter(\.isFinite).max() ?? 0, 0.1) * 1.12
        let labels = m.bands.map { $0.centerHz >= 1000 ? String(format: "%.0fk", $0.centerHz / 1000) : String(format: "%.0f", $0.centerHz) }
        let valid = values.filter(\.isFinite).count
        return ResponsePlot(
            title: "频率相关 RT60 · 近似倍频程",
            caption: "T20 外推 · " + String(valid) + "/" + String(values.count) + " 频带拟合有效 · 空缺表示不可靠",
            spec: PlotSpec(xs: values.indices.map(Double.init), ys: values,
                           xRange: -0.4...max(0.4, Double(values.count)-0.6), yRange: 0...maxTime,
                           xTicks: values.indices.map(Double.init), yTicks: [0, maxTime/2, maxTime],
                           vMarks: [], hMarks: [(m.designRT60, JacketTheme.accentWarm.opacity(0.5))], shading: [],
                           color: JacketTheme.accent,
                           xLabel: { labels.indices.contains(Int($0)) ? labels[Int($0)] : "" },
                           yLabel: { String(format: "%.2fs", $0) }, pointsOnly: true)
        )
        .accessibilityLabel("频率相关 RT60，" + zip(labels, values).map { label, value in
            label + " " + (value.isFinite ? String(format: "%.2f 秒", value) : "不可靠")
        }.joined(separator: "，"))
    }
}

/// Both Jacket taps and image-source paths come from the actual processing
/// configuration. This is deliberately not a prediction of the binaural IR.
struct EarlyReflectionPreview: View, Equatable {
    static func == (lhs: EarlyReflectionPreview, rhs: EarlyReflectionPreview) -> Bool { lhs.settings == rhs.settings }

    let settings: SpatialSettings
    @ViewState private var channel = 0

    var body: some View {
        let hasCenter = settings.usesRays && (settings.usesIndependentCenter || settings.usesFiveDirections)
        let side = channel == 2 && !hasCenter ? 0 : channel
        let taps = SpatialRoomProcessor.earlyTaps(settings: settings, side: side)
        let end = max(5.0, (taps.map(\.milliseconds).max() ?? 0) * 1.16)
        let floor = min(-65, (taps.map(\.gainDb).min() ?? -65) - 5)
        VStack(alignment: .leading, spacing: 6) {
            Picker("反射声源", selection: Binding(get: { side }, set: { channel = $0 })) {
                Text(settings.layout == .msThree && !settings.usesRays ? "Mid · 中置" : "左声源").tag(0)
                if hasCenter { Text("中置").tag(2) }
                Text(settings.layout == .msThree && !settings.usesRays ? "Side · 两侧" : "右声源").tag(1)
            }.pickerStyle(.segmented)
            if taps.isEmpty {
                Text("该声源发送量为零，无早期反射。").font(.caption).foregroundStyle(.secondary)
            } else {
                ResponsePlot(title: "早期反射 · 相对干声电平",
                             caption: String(format: "%d 条路径 · 首达 %.1f ms", taps.count, taps.first?.milliseconds ?? 0),
                             spec: PlotSpec(xs: [0] + taps.map(\.milliseconds), ys: [0] + taps.map(\.gainDb),
                                            xRange: -end*0.03...end, yRange: floor...2,
                                            xTicks: [0.05, 0.3, 0.55, 0.8].map { $0*end },
                                            yTicks: [floor, (floor/2).rounded(), 0], vMarks: [], hMarks: [], shading: [],
                                            color: JacketTheme.accentWarm,
                                            xLabel: { String(format: "%.1fms", $0) }, yLabel: { String(format: "%.0f", $0) },
                                            stems: true))
                if !settings.usesCalibratedRoom {
                Text(settings.usesRays ? "0 ms 为直达声参考；仅绘制一次镜像反射的相对延迟和发送增益，不含 Apple 距离模型、HRTF 或预设混响。"
                      : "0 ms 为干声参考；使用当前发送量、电平及延迟，未计入随信号变化的瞬态保护。")
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if settings.usesCalibratedRoom { PathDetails(settings:settings,side:side) }
        }
        .onChange(of:hasCenter) { _, active in
            if !active && channel == 2 { channel = 0 }
        }
    }
}

private struct PathDetails: View {
    let settings: SpatialSettings
    let side: Int
    @ViewState private var etc: [Double] = []
    @ViewState private var reading = ""
    @ViewState private var probing = false
    @ViewState private var task: Task<Void,Never>?
    @ViewState private var stats: DirectionalRoom.Reference?
    private struct Request: Equatable { let s: SpatialSettings; let index: Int }
    private func db(_ value:Double?) -> String {
        value.map { String(format:"%.1f dB",$0) } ?? "—"
    }
    var body: some View {
        let paths = DirectionalRoom.paths(settings,side:side)
        let send = DirectionalRoom.earlySend(settings)
        VStack(alignment:.leading,spacing:6) {
            if let stats {
                LabeledContent("模型 DRR",value:db(stats.drrDB))
                LabeledContent("直达 / 早反射",value:db(stats.earlyRatioDB))
                LabeledContent("模型 C80",value:db(stats.c80DB))
                LabeledContent("模型能量 · 直达 / ER / LR",
                               value:String(format:"%.1f / %.1f / %.1f%%", 100 * stats.directEnergyFraction,
                                            100 * stats.earlyEnergyFraction, 100 * stats.lateEnergyFraction))
                LabeledContent("首条早反射相对直达",value:stats.earliestReflectionMilliseconds.map {
                    String(format:"%.2f ms",$0)
                } ?? "—")
            }
            Text("48 kHz 参考脉冲，按各路径中频能量与晚混响响应估算。未计入双耳滤波、路径干涉、动态湿声预算及头部移动。")
                .font(.caption).foregroundStyle(.secondary)
            Button(probing ? "正在测量…" : "测量当前声源的双耳响应") {
                let s=settings, i=side
                probing=true
                task=Task {
                    let result = await AppleWorker.measureRoom(s,side:i)
                    guard !Task.isCancelled else { return }
                    let lines = result.components(separatedBy:"\n")
                    etc = lines.first(where: { $0.hasPrefix("ETC=") })?.dropFirst(4)
                        .split(separator:",").compactMap { Double($0) } ?? []
                    reading=lines.filter { !$0.hasPrefix("ETC=") }.joined(separator:"\n")
                    probing=false
                }
            }.disabled(probing)
            if !reading.isEmpty && !etc.isEmpty {
                ResponsePlot(title:"双耳能量时间曲线 · ETC",caption:"双耳功率相加 · 每 2 ms 一点 · 相对最大分箱",
                    spec:PlotSpec(xs:etc.indices.map { Double($0)*2 },ys:etc,
                        xRange:0...250,yRange:-90...0,xTicks:[0,50,100,150,200,250],yTicks:[-90,-60,-30,0],
                        vMarks:[(80,JacketTheme.accentWarm)],hMarks:[],shading:[],color:JacketTheme.accent,
                        xLabel:{String(format:"%.0f ms",$0)},yLabel:{String(format:"%.0f",$0)}))
            }
            if !reading.isEmpty { Text(reading).font(.caption).textSelection(.enabled) }
            DisclosureGroup("路径与分频增益") {
                Grid(alignment:.leading,horizontalSpacing:9,verticalSpacing:5) {
                    GridRow { Text("路径"); Text("ms"); Text("低频"); Text("中频"); Text("高频") }
                    ForEach(Array(paths.enumerated()),id:\.offset) { _, p in
                        let level = send > 0 ? 20*log10(p.gain*send) : nil
                        GridRow {
                            Text(p.surface)
                            Text(String(format:"%.2f",1000*p.relativeDelaySeconds))
                            Text(db(level.map { $0+p.lowShelfDB }))
                            Text(db(level))
                            Text(db(level.map { $0+p.highShelfDB }))
                        }
                    }
                }.font(.caption).monospacedDigit()
                Text("中频 = 早反射电平 + 20 log₁₀(发送量 × 路径系数)。低、高频为搁架滤波的目标增益。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { task?.cancel(); probing=false }
        .task(id:Request(s:settings,index:side)) {
            task?.cancel(); probing=false; reading=""
            stats = nil
            let s = settings, i = side
            do { try await Task.sleep(nanoseconds:180_000_000) } catch { return }
            let result = await Task.detached(priority:.utility) { DirectionalRoom.reference(s,side:i) }.value
            if !Task.isCancelled { stats = result }
        }
    }
}
