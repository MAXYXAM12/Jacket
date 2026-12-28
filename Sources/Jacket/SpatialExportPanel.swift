import AppKit
import JacketCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class SpatialExportPanel: ObservableObject {
    struct Outcome: Identifiable {
        let id = UUID()
        let message: String
        let url: URL?
    }

    @Published var outcome: Outcome?
    @Published private(set) var title: String?
    @Published private(set) var fraction: Double?
    @Published private(set) var cancelling = false
    weak var playback: AudioPlayer?
    private var job: Task<Void,Never>?
    private var selectingDestination = false

    func choose(track:Track,player:AudioPlayer) {
        guard job == nil, !selectingDestination else { return }
        playback = player
        let settings: SpatialExportSettings
        var solo = false
        if player.spatialSettings.layout == .adaptive && player.primaryAmbientAudition != .combined {
            let choice = NSAlert()
            choice.messageText = "选择导出内容"
            choice.informativeText = "当前正在独听。默认导出完整混音。"
            choice.addButton(withTitle:"完整混音")
            choice.addButton(withTitle:"仅导出" + player.primaryAmbientAudition.title)
            choice.addButton(withTitle:"取消")
            switch choice.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn: solo = true
            default: return
            }
        }
        do { settings = try player.spatialExportSettings(for:track,solo:solo) }
        catch { outcome = Outcome(message:error.localizedDescription,url:nil); return }

        let panel = NSSavePanel()
        panel.title = "导出空间音频"
        panel.message = settings.summary + "\n重新播放导出的文件时，请关闭空间处理以避免重复渲染。"
        panel.allowedContentTypes = [.wav]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = String(track.title.replacingOccurrences(of:"/",with:"-")
            .replacingOccurrences(of:":",with:"-").prefix(120)) + " - Jacket.wav"
        selectingDestination = true
        let chooseDestination: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.selectingDestination = false
            guard response == .OK, let url = panel.url else { return }
            let replace = FileManager.default.fileExists(atPath:url.path)
            self.start(track:track,destination:url,settings:settings,replace:replace)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for:window,completionHandler:chooseDestination)
        } else {
            panel.begin(completionHandler:chooseDestination)
        }
    }

    private func start(track:Track,destination:URL,settings:SpatialExportSettings,replace:Bool) {
        fraction = nil
        title = track.title
        cancelling = false
        job = Task { [weak self] in
            guard let self else { return }
            defer { self.job = nil; self.title = nil; self.fraction = nil; self.cancelling = false }
            do {
                let result = try await SpatialWAVExport.write(source:track.url,to:destination,settings:settings,
                                                               allowReplacing:replace) { value in
                    if case let .rendering(p) = value { self.fraction = p }
                }
                let info = String(format:"%.4g kHz · 双耳立体声 · 32-bit Float WAV",result.sampleRate/1000)
                let peak = result.samplePeak > 1 ? "\n样本峰值超过 0 dBFS；浮点文件保留超量程数据，转整数或播放前建议衰减。" : ""
                self.outcome = Outcome(message:destination.lastPathComponent+"\n"+info+"\n"+result.signalPath+"\nPCM 回读校验通过"+peak+"\n试听时请关闭 Jacket 和系统空间化。",url:destination)
            } catch {
                if !Task.isCancelled {
                    self.outcome = Outcome(message:error.localizedDescription,url:nil)
                }
            }
        }
    }

    func cancel() {
        cancelling = job != nil
        job?.cancel()
    }
}

struct SpatialExportPresentation: ViewModifier {
    @ObservedObject var controller: SpatialExportPanel
    func body(content:Content) -> some View {
        content
            .overlay(alignment:.topTrailing) {
                if let title = controller.title {
                    VStack(alignment:.leading,spacing:8) {
                        Text(controller.cancelling ? "正在取消…" : "导出空间音频").font(.headline)
                        Text(title).lineLimit(1).foregroundStyle(.secondary)
                        if let value = controller.fraction { ProgressView(value:value) }
                        else { ProgressView("正在准备曲目…").controlSize(.small) }
                        Button("取消导出") { controller.cancel() }.disabled(controller.cancelling)
                    }
                    .padding(14).frame(width:275)
                    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
                    .padding(18)
                    .shadow(radius:8)
                    .accessibilityElement(children:.contain)
                }
            }
            .alert(controller.outcome?.url == nil ? "无法导出空间音频" : "已导出空间音频",
                   isPresented:Binding(get:{ controller.outcome != nil },set:{ if !$0 { controller.outcome = nil } }),
                   presenting:controller.outcome) { outcome in
                if let url = outcome.url {
                    Button("直通试听并替换队列") { controller.playback?.auditionExport(url) }
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Button("关闭",role:.cancel) {}
            } message: { outcome in Text(outcome.message) }
    }
}
