import AVFoundation
import AppKit
import JacketCore
import SwiftUI

/// Apple Music catalogue browser / downloader.
///
/// It deliberately only ever downloads what Apple serves publicly: the
/// 30-second preview files, or any direct audio URL the user pastes. Full
/// Apple Music tracks are FairPlay-protected; this screen explains that and
/// points at the legitimate paths (purchase, or import files already in the
/// macOS Music library) instead of pretending to bypass it.
struct MusicDownloaderView: View {
    @EnvironmentObject private var library: LibraryStore
    @ViewState private var query = ""
    @ViewState private var useMusicKit = false
    @ViewState private var storefront = "cn"
    @ViewState private var results: [CatalogTrack]
    @ViewState private var isBusy = false
    @ViewState private var statusText: String?
    @ViewState private var errorText: String?
    @ViewState private var downloading: Set<Int> = []
    @ViewState private var finished: Set<Int> = []
    @ViewState private var hoveredID: Int?

    private let storefronts = MusicCatalog.storefronts

    /// `snapshotResults` only exists so the offscreen layout review
    /// (`JACKET_UI=download`) can render populated rows without network.
    init(snapshotResults: [CatalogTrack] = []) {
        _results = ViewState(initialValue: snapshotResults)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchBar
            content
            footer
        }
        .background(JacketTheme.background)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("流媒体")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(JacketTheme.accent)
                Text("下载")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("搜索 Apple Music 目录，下载公开试听片段，或把直链 / 已购文件收进曲库。")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([MusicCatalog.downloadsDirectory])
                } label: {
                    Label("在访达中显示下载目录", systemImage: "folder")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .handCursor()
                .foregroundStyle(JacketTheme.secondaryText)

                Menu {
                    Button("选择文件…") { importMusicLibrary() }
                    Button("索引整个「音乐」资料库文件夹") { importMusicFolder() }
                } label: {
                    Label("从「音乐」资料库导入", systemImage: "music.note.house")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(JacketTheme.accent)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    // MARK: - Search

    private var searchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(JacketTheme.secondaryText)
                    TextField("搜索曲目、歌手、专辑，或粘贴 Apple Music 链接 / 音频直链", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .onSubmit { submit() }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(JacketTheme.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 0.7)
                }

                Toggle("MusicKit",isOn:$useMusicKit)
                    .help("按当前 Apple Music 账户地区查找曲目信息，仅搜索时请求授权。")
                    .fixedSize()
                Menu {
                    ForEach(storefronts, id: \.code) { item in
                        Button(item.name) { storefront = item.code }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 10))
                        Text(storefronts.first { $0.code == storefront }?.name ?? "地区")
                            .font(.system(size: 10, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                    }
                    .foregroundStyle(JacketTheme.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.05), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(useMusicKit)

                Button {
                    submit()
                } label: {
                    Text(isBusy ? "处理中…" : "搜索 / 下载")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .handCursor()
                .controlSize(.regular)
                .disabled(isBusy || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let statusText {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                    Text(statusText)
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Spacer()
                }
                .frame(height: 14)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let errorText {
            emptyState(
                symbol: "exclamationmark.triangle",
                title: "没有结果",
                detail: errorText
            )
        } else if results.isEmpty {
            emptyState(
                symbol: "waveform.badge.plus",
                title: "搜索或粘贴链接",
                detail: """
                这里做轻量下载：30 秒公开试听、任意音频直链、本机「音乐」App 已购文件。\
                要下完整曲目，用左栏「Apple Music」——网页里每张专辑旁和每首歌右侧都有 ⤓，\
                点了就交给本机的 apple-music-downloader（wrapper + HiRes 那套流程）跑，\
                完成后自动收进 Jacket 曲库。
                """
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(results) { track in
                        row(track)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            }
        }
    }

    private func row(_ track: CatalogTrack) -> some View {
        let isDownloading = downloading.contains(track.id)
        let isDone = finished.contains(track.id)
        let hovering = hoveredID == track.id

        return HStack(spacing: 12) {
            artwork(track)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(track.genre)
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.tertiaryText)
                .lineLimit(1)
                .frame(width: 96, alignment: .trailing)

            Text(track.durationText)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(JacketTheme.secondaryText)
                .frame(width: 40, alignment: .trailing)

            if isDownloading {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 74)
            } else if isDone {
                Label("已加入", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                    .labelStyle(.titleAndIcon)
                    .frame(width: 74)
            } else {
                Button {
                    if let preview = track.previewURL {
                        download(track, from: preview)
                    }
                } label: {
                    Label("试听 30s", systemImage: "arrow.down.circle")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .handCursor()
                .foregroundStyle(track.previewURL == nil ? JacketTheme.tertiaryText : JacketTheme.accent)
                .disabled(track.previewURL == nil)
                .frame(width: 74)
                .help(track.previewURL == nil ? "该条目没有公开试听片段" : "下载公开试听片段并加入曲库")
            }

            Button {
                if let url = track.storeURL { NSWorkspace.shared.open(url) }
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .handCursor()
            .foregroundStyle(JacketTheme.secondaryText)
            .help("在 Apple Music 中打开")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? Color.white.opacity(0.06) : Color.white.opacity(0.025))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(hovering ? 0.10 : 0.05), lineWidth: 0.7)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredID = hovering ? track.id : (hoveredID == track.id ? nil : hoveredID)
        }
    }

    private func artwork(_ track: CatalogTrack) -> some View {
        Group {
            if let url = track.artworkURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholderArtwork
                    }
                }
            } else {
                placeholderArtwork
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.6)
        }
    }

    private var placeholderArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 13))
                .foregroundStyle(JacketTheme.tertiaryText)
        }
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(JacketTheme.secondaryText)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(detail)
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 9))
            Text("下载目录：\(MusicCatalog.downloadsDirectory.path)")
                .font(.system(size: 9, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .foregroundStyle(JacketTheme.tertiaryText)
        .padding(.horizontal, 26)
        .padding(.vertical, 9)
    }

    // MARK: - Actions

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        errorText = nil
        statusText = nil

        if let url = URL(string: text), text.lowercased().hasPrefix("http") {
            if MusicCatalog.isAppleMusicLink(url) {
                Task { await resolve(link: url) }
            } else {
                Task { await downloadDirect(url) }
            }
            return
        }
        Task { await search(text) }
    }

    @MainActor
    private func search(_ term: String) async {
        isBusy = true
        statusText = "正在搜索 Apple Music…"
        defer {
            isBusy = false
            statusText = nil
        }
        do {
            if useMusicKit {
                do {
                    results = try await NativeMusicSearch.find(term)
                    finished = []
                    if results.isEmpty { errorText = "该地区没有匹配的 Apple Music 曲目" }
                } catch {
                    errorText = "MusicKit 无法搜索，请关闭此选项后使用公开目录。\(error.localizedDescription)"
                }
                return
            }
            let outcome = try await MusicCatalog.searchAcrossStorefronts(
                term: term,
                preferred: storefront
            )
            results = outcome.tracks
            finished = []
            if outcome.tracks.isEmpty {
                errorText = "「\(term)」没有找到曲目，换个关键词或切换地区试试。"
            } else {
                storefront = outcome.storefront
                statusText = "找到 \(outcome.tracks.count) 首曲目 · 结果来自\(regionName(outcome.storefront))"
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func resolve(link: URL) async {
        isBusy = true
        statusText = "正在解析链接…"
        defer {
            isBusy = false
            statusText = nil
        }
        do {
            let found = try await MusicCatalog.lookup(appleMusicURL: link, country: storefront)
            results = found
            finished = []
            let region = MusicCatalog.storefront(in: link) ?? storefront
            storefront = region
            statusText = "找到 \(found.count) 首曲目 · 结果来自\(regionName(region))"
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func download(_ track: CatalogTrack, from url: URL) {
        downloading.insert(track.id)
        statusText = "正在下载 \(track.title)…"
        Task {
            defer {
                downloading.remove(track.id)
                statusText = nil
            }
            do {
                let file = try await MusicCatalog.download(
                    from: url,
                    suggestedName: "\(track.artist) - \(track.title)"
                )
                await library.importFiles([file])
                finished.insert(track.id)
                statusText = "已加入曲库：\(file.lastPathComponent)"
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    @MainActor
    private func downloadDirect(_ url: URL) async {
        isBusy = true
        statusText = "正在下载直链…"
        defer {
            isBusy = false
            statusText = nil
        }
        do {
            let name = url.deletingPathExtension().lastPathComponent
            let file = try await MusicCatalog.download(from: url, suggestedName: name)
            await library.importFiles([file])
            statusText = "已加入曲库：\(file.lastPathComponent)"
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func regionName(_ code: String) -> String {
        storefronts.first { $0.code == code }?.name ?? code.uppercased()
    }

    private func importMusicFolder() {
        guard let music = FileManager.default
            .urls(for: .musicDirectory, in: .userDomainMask).first else { return }
        let media = music.appendingPathComponent("Music/Media", isDirectory: true)
        guard FileManager.default.fileExists(atPath: media.path) else {
            errorText = "没有找到「音乐」资料库文件夹（~/Music/Music/Media）。先在「音乐」App 里下载或导入曲目，或改用「选择文件…」。"
            return
        }
        Task { await library.importFolder(media) }
    }

    private func importMusicLibrary() {
        let files = FilePicker.chooseMusicLibraryFiles()
        guard !files.isEmpty else { return }
        Task {
            await library.importFiles(files)
        }
    }
}
