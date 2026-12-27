import SwiftUI
import JacketCore

struct AboutJacket: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    private let repository = URL(string: "https://github.com/MAXYXAM12/Jacket")!
    @ViewState private var checking = false
    @ViewState private var result = ""
    @ViewState private var available: String?

    var body: some View {
        Section {
            HStack(spacing: 14) {
                AppIconBadge().frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Jacket").font(.title2.bold())
                    Text("版本 \(version) · 构建 \(build)").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if JacketAppVariant.isLocalExperiment {
                    Text("本地试验版").font(.caption)
                } else {
                    Button(checking ? "正在检查…" : "检查软件更新") { checking = true }
                        .disabled(checking)
                }
            }.padding(.vertical, 6)
            if !result.isEmpty {
                HStack {
                    Text(result)
                    Spacer()
                    if let available {
                        Link("查看新版本", destination: repository.appendingPathComponent("releases/tag/" + available))
                    }
                }
            }
            Link("在 GitHub 上查看 Jacket", destination: repository)
            Link("发行记录与 DMG 下载", destination: repository.appendingPathComponent("releases"))
        } header: {
            Label("关于 Jacket", systemImage: "info.circle")
        } footer: {
            Text(JacketAppVariant.isLocalExperiment ? "本地试验版使用独立曲库与设置，不查询更新。" : "点击检查时仅查询 GitHub 上的最新正式版。下载与安装由你确认。")
        }
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            result = ""
            available = nil
            do {
                let url = URL(string: "https://api.github.com/repos/MAXYXAM12/Jacket/releases/latest")!
                var request = URLRequest(url:url, cachePolicy:.reloadIgnoringLocalCacheData, timeoutInterval:12)
                request.setValue("Jacket/\(version)", forHTTPHeaderField:"User-Agent")
                let (data,response) = try await URLSession.shared.data(for:request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    result = "GitHub 暂时不可用，请稍后重试或查看发行记录。"
                    return
                }
                let release = try JSONDecoder().decode(JacketRelease.self,from:data)
                guard let newer = release.isNewer(than:version) else {
                    result = "无法比较版本，请查看发行记录。"
                    return
                }
                if newer { available = release.tag_name }
                result = newer ? "发现新版本 \(release.tag_name)" : "没有更新的正式版。"
            } catch {
                result = "检查失败，请重试。\(error.localizedDescription)"
            }
        }
    }
}
