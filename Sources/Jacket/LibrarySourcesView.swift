import JacketCore
import SwiftUI

struct LibrarySourcesView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    @ViewState private var removing: String?
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("曲库来源").font(.title2.bold())
                Spacer()
                if library.isImporting { ProgressView().controlSize(.small) }
                Button("添加音乐…", action: add)
            }
            Text("文件夹每分钟自动更新。单独添加的文件会一直保留，直到你移除该来源。")
                .font(.callout).foregroundStyle(.secondary)
            TextField("搜索名称或路径", text: $search).textFieldStyle(.roundedBorder)
            List {
                Section("自动更新的文件夹 · \(library.folders.count)") {
                    ForEach(library.folders.filter(matches), id: \.self) { path in
                        row(path, folder: true)
                    }
                }
                Section("单独添加的文件 · \(library.individualFiles.count)") {
                    ForEach(library.individualFiles.filter(matches).sorted(), id: \.self) { path in
                        row(path, folder: false)
                    }
                }
            }
            .overlay {
                if library.folders.isEmpty && library.individualFiles.isEmpty {
                    ContentUnavailableView("暂无来源", systemImage: "folder")
                }
            }
            HStack {
                Text(library.statusMessage ?? "只建立索引，不复制文件。")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 590, height: 460)
        .alert("移除曲库来源？", isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { path in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                if library.folders.contains(path) { library.removeFolder(path) }
                else { library.removeSingle(path) }
            }.disabled(library.isImporting)
        } message: { path in
            Text("\(path)\n将移除此来源独有的曲目、收藏和播放记录，不删除磁盘文件。")
        }
    }

    private func matches(_ path: String) -> Bool {
        search.isEmpty || path.localizedCaseInsensitiveContains(search)
    }

    private func row(_ path: String, folder: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: folder ? "folder" : "music.note").frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1)
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if library.incompleteFolders.contains(path) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    .help("未完整读取，已保留原有索引")
            }
            Button("移除…") { removing = path }.disabled(library.isImporting).buttonStyle(.borderless)
        }.help(path).padding(.vertical, 4)
    }
}
