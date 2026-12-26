import AppKit
import SwiftUI
import UniformTypeIdentifiers
import JacketCore

struct ListeningPresetView: View {
    @EnvironmentObject private var player: AudioPlayer
    @ObservedObject var session: LiveInputSession
    @Binding var draftPending: Bool
    @AppStorage("jacket.presets.v1") private var data=Data()
    @ViewState private var presets:[ListeningPreset]=[]
    @ViewState private var name=""
    @ViewState private var message=""
    @ViewState private var failure:String?
    @ViewState private var deleting:ListeningPreset?
    @ViewState private var applying:ListeningPreset?
    @ViewState private var readFailure=false
    var body:some View {
        Form {
            Section {
                HStack {
                    TextField("预设名称，例如 夜间观影",text:$name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { save() }
                    Button("保存当前参数",action:save)
                        .buttonStyle(.borderedProminent)
                        .disabled(draftPending || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                if draftPending { Text("空间音频有未应用的草稿，请先应用或撤销更改。").foregroundStyle(.orange) }
                Text(player.spatialSettings.signalPath).font(.callout).foregroundStyle(.secondary)
            } header: { Label("新建预设",systemImage:"bookmark") }
            footer: { Text("保存已应用的空间、房间、头动、升频滤波和电平参数。设备选择、固定 96 kHz 偏好、硬件音量、独占和外部输入来源保持本机设置。") }
            Section {
                HStack {
                    Button("导入 JSON…",action:importFile)
                    Spacer()
                    if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
                if presets.isEmpty { Text("保存或导入后，预设会出现在这里。").foregroundStyle(.secondary) }
                ForEach(presets) { item in
                    HStack(spacing:12) {
                        VStack(alignment:.leading,spacing:4) {
                            Text(item.name).font(.headline).lineLimit(2)
                            Text(summary(item)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        Spacer()
                        Button("应用") { applying=item }.disabled(session.busy || session.awaitingTapCleanup || draftPending)
                        Menu {
                            Button("导出 JSON…") { export(item) }
                            Button("删除…",role:.destructive) { deleting=item }
                        } label: { Image(systemName:"ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("管理 "+item.name)
                    }.padding(.vertical,4)
                }
            } header: { Label("我的预设",systemImage:"square.stack") }
            footer: { Text(session.busy ? "停止外部输入后可以应用预设。" : "导入只加入列表，同名文件自动编号。应用会按需重新准备当前曲目。") }
        }
        .formStyle(.grouped).disabled(readFailure)
        .onAppear {
            guard !data.isEmpty else { return }
            do { presets=try JSONDecoder().decode([ListeningPreset].self,from:data).map { try $0.validated() } }
            catch { readFailure=true; failure="无法读取预设库。原数据已保留。" }
        }
        .alert("预设操作失败",isPresented:Binding(get:{failure != nil},set:{if !$0 { failure=nil }})) {
            Button("好") { failure=nil }
        } message:{Text(failure ?? "")}
        .confirmationDialog("删除预设？",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting=nil }}),presenting:deleting) { p in
            Button("删除“"+p.name+"”",role:.destructive) { perform { try store(presets.filter{$0.id != p.id}); message="已删除" } }
        }
        .confirmationDialog("应用预设？",isPresented:Binding(get:{applying != nil},set:{if !$0 { applying=nil }}),presenting:applying) { p in
            Button("应用“"+p.name+"”") { perform { try player.applyListeningPreset(p); message="已应用 "+p.name } }
        } message: { p in
            Text(summary(p)+(p.spatial.enabled && p.spatial.trackingEnabled && !p.spatial.manualYawEnabled ? " · 包含头动追踪设置，可能启用摄像头或耳机传感器。" : ""))
        }
    }
    private func summary(_ p:ListeningPreset)->String {
        let src=p.upsampling ? p.converter.title+" · "+String(p.converter == .jacket ? p.filter.effectiveUpsamplingFactor(p.factor):p.factor)+"×" : "原采样率"
        let levels=p.normalization ? String(format:"%.1f LUFS",p.targetLUFS) : "不归一化"
        return [p.spatial.signalPath,src,levels].joined(separator:" · ")
    }
    private func perform(_ operation:() throws -> Void) {
        do { try operation() } catch { failure=error.localizedDescription }
    }
    private func store(_ new:[ListeningPreset]) throws {
        let encoded=try JSONEncoder().encode(new)
        data=encoded
        presets=new
    }
    private func save() {
        guard !draftPending,!readFailure else { return }
        perform {
            let p=try player.listeningPreset(name:name).validated()
            guard !presets.contains(where:{$0.name.localizedCaseInsensitiveCompare(p.name) == .orderedSame}) else {
                failure="已有同名预设，请换一个名称。"; return
            }
            try store([p]+presets)
            name=""; message="已保存 "+p.name
        }
    }
    private func importFile() {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.json]; panel.allowsMultipleSelection=false; panel.canChooseDirectories=false
        guard panel.runModal() == .OK,let url=panel.url else { return }
        perform {
            let file=try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            let bytes=try file.read(upToCount:ListeningPreset.fileLimit+1) ?? Data()
            let p=try ListeningPreset.imported(bytes,existing:presets)
            try store([p]+presets); message="已导入 "+p.name
        }
    }
    private func export(_ item:ListeningPreset) {
        let panel=NSSavePanel()
        panel.allowedContentTypes=[.json]
        panel.nameFieldStringValue=item.name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")+".json"
        guard panel.runModal() == .OK,let url=panel.url else { return }
        perform { try item.exported().write(to:url,options:.atomic); message="已导出 "+item.name }
    }
}
