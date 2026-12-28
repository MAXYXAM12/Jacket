import SwiftUI
import JacketCore
import AppKit

/// Shared viewer for actual local and live-input paths. No renderer tap is
/// inserted merely to display this view.
struct PipelineInspector: View {
    let report: PipelineReport
    @ViewState private var expanded = false
    @ViewState private var showEvents = false

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(report.rows) { row in
                HStack(alignment:.top,spacing:10) {
                    VStack(spacing:3) {
                        Circle().fill(color(row.state)).frame(width:9,height:9)
                        if row.id != report.rows.last?.id {
                            Rectangle().fill(.secondary.opacity(0.22)).frame(width:1,height:28)
                        }
                    }.padding(.top,4)
                    VStack(alignment:.leading,spacing:3) {
                        HStack {
                            Text(row.title).font(.system(size:12,weight:.semibold))
                            Spacer()
                            Text(row.state).font(.caption).foregroundStyle(color(row.state))
                        }
                        Text(row.detail).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            if !report.spatialParameters.isEmpty || !report.observations.isEmpty {
                DisclosureGroup("实际 PCM 与有效参数",isExpanded:$expanded) {
                    ForEach(report.spatialParameters,id:\.self) { Text($0).font(.caption).textSelection(.enabled) }
                    ForEach(Array(report.observations.enumerated()),id:\.offset) { _, o in
                        VStack(alignment:.leading,spacing:5) {
                            Text(o.label).font(.caption.weight(.medium))
                            Text(String(format:"%.4g kHz · %dch · %d 帧 · 非有限抽样 %d",o.rate/1000,o.channels,o.frames,o.nonfiniteSamples))
                                .font(.caption2).foregroundStyle(.secondary)
                            ForEach(o.sampledRMSDBFS.indices,id:\.self) { c in
                                HStack(spacing:8) {
                                    Text("\(c+1)").font(.caption2).monospacedDigit()
                                    ProgressView(value:max(0,min(1,(o.sampledRMSDBFS[c]+90)/90)))
                                    Text(String(format:"RMS %.1f / 峰值 %.1f dBFS",o.sampledRMSDBFS[c],o.sampledPeakDBFS[c]))
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }.padding(.vertical,3)
                    }
                    Text("每声道均匀抽样估计 RMS / 峰值，非整曲真峰值。Apple 内部节点和 DAC 模拟输出未采样。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !report.events.isEmpty {
                DisclosureGroup("准备过程时间线",isExpanded:$showEvents) {
                    ForEach(Array(report.events.enumerated()),id:\.offset) { _, e in
                        HStack(alignment:.firstTextBaseline) {
                            Text(String(format:"%7.2f s",e.elapsedMS/1000)).font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(e.message).font(.caption)
                        }
                    }
                }
            }
            Button("复制链路诊断 JSON") {
                let encoder=JSONEncoder(); encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
                if let bytes=try? encoder.encode(report),let text=String(data:bytes,encoding:.utf8) {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text,forType:.string)
                }
            }.buttonStyle(.bordered)
        }
        .padding(.vertical,6)
    }
    private func color(_ state:String)->Color {
        if state == "失败" || state == "时钟不一致" { return .red }
        if state == "警告" || state.contains("处理中") || state.contains("部分") || state == "通知" { return .orange }
        if state.hasPrefix("已") || state == "运行状态" { return .green }
        return .secondary
    }
}
