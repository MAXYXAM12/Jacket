import JacketCore
import SwiftUI

/// Apple Music, woven into the window instead of boxed inside a browser: no
/// address bar, no page chrome around the content, and the web player's own
/// bottom bar removed so Jacket's transport is the one that drives it.
struct AppleMusicPane: View {
    @EnvironmentObject private var session: AppleMusicSession
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var downloader: AppleMusicDownloadTool
    @EnvironmentObject private var runtime: AppleMusicRuntime
    @ObservedObject private var bridge = WebAudioBridge.shared

    @ViewState private var query = ""
    @ViewState private var bridgeStopWork: DispatchWorkItem?

    private let storefronts = MusicCatalog.storefronts

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .top) {
                AppleMusicWebHost(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !session.isPageReady {
                    JacketTheme.background
                    if let message = session.loadFailureMessage {
                        loadFailureView(message)
                    } else {
                        loadingPlaceholder
                    }
                }

                if session.isLoading, session.isPageReady {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(JacketTheme.accent)
                        .frame(height: 2)
                }
            }
        }
        .background(JacketTheme.background)
        .onAppear {
            session.attach(library: library)
            session.downloadTool = downloader
            downloader.attach(library: library)
            downloader.attach(runtime: runtime)
            downloader.onBusyChanged = { [weak session] busy in
                session?.setWebDownloadBusy(busy)
            }
            session.loadIfNeeded()
            Task { await runtime.refresh() }
            if ProcessInfo.processInfo.environment["JACKET_AM_DEBUG"] == "1" {
                Task { @MainActor in
                    for round in 0..<4 {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        let view = session.webView
                        let js = """
                        JSON.stringify({
                          w: innerWidth, h: innerHeight,
                          text: document.body ? document.body.innerText.length : -1,
                          head: document.body ? document.body.innerText.replace(/\\s+/g,' ').slice(0, 180) : '',
                          rows: document.querySelectorAll('.songs-list-row').length,
                          jacket: typeof window.__jacket
                        })
                        """
                        var dom = "nil"
                        do {
                            let value = try await view.evaluateJavaScript(js)
                            dom = (value as? String) ?? "nonstring:\(value)"
                        } catch {
                            dom = "ERR \(error.localizedDescription)"
                        }
                        NSLog(
                            "AMPROBE %d frame=%@ ready=%d loading=%d dom=%@",
                            round, NSStringFromRect(view.frame),
                            session.isPageReady ? 1 : 0, view.isLoading ? 1 : 0, dom
                        )
                    }
                }
            }
        }
        .sheet(isPresented: $runtime.presentsPanel) {
            DownloadCenterSheet(downloader: downloader, runtime: runtime)
                .preferredColorScheme(.dark)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            session.recoverIfNeeded()
        }
        .onChange(of: session.isPlaying) { _, playing in
            // Two transports must never run at once: starting the web player
            // stops local playback, which also releases the device from Hog
            // Mode so WebKit can actually open it.
            if playing, player.isPlaying {
                player.stop()
            }
            guard bridge.isEnabled else { return }
            bridgeStopWork?.cancel()
            if playing {
                bridgeStopWork = nil
                if !bridge.isActive { WebAudioBridge.shared.start() }
            } else {
                // Don't tear the chain down for a track change or a brief
                // pause; give the web player two seconds to resume.
                let work = DispatchWorkItem { WebAudioBridge.shared.stop() }
                bridgeStopWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "music.note.tv")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(JacketTheme.accent)
                Text("Apple Music")
                    .font(.system(size: 12, weight: .semibold))
                Text(regionName)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(JacketTheme.tertiaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.white.opacity(0.07), in: Capsule())
            }

            Spacer(minLength: 12)

            searchField

            Button {
                runtime.presentPanel(tab: downloader.isBusy ? .jobs : (runtime.isReady ? .jobs : .environment))
            } label: {
                HStack(spacing: 5) {
                    if downloader.isBusy || runtime.isPreparing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(JacketTheme.accent)
                    } else {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 5, height: 5)
                    }
                    Text(downloader.isBusy
                         ? (downloader.statusSummary ?? runtime.statusLabel)
                         : runtime.statusLabel)
                        .font(.system(size: 9))
                        .foregroundStyle(
                            downloader.isBusy || runtime.isPreparing
                                ? JacketTheme.accent
                                : (runtime.needsAttention ? JacketTheme.accentWarm : JacketTheme.secondaryText)
                        )
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.05), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
                }
                .frame(maxWidth: 200, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("下载环境与任务队列")

            Button {
                session.downloadCurrentPage()
            } label: {
                Image(systemName: downloader.isBusy ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(downloader.isBusy ? JacketTheme.accent : JacketTheme.secondaryText)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .handCursor()
            .disabled(!session.canDownloadCurrentPage)
            .help(session.canDownloadCurrentPage
                  ? "用内置的 apple-music-downloader 下载这一页（首次会自动准备容器与登录）"
                  : "打开专辑、单曲或播放列表页才能下载")

            Button {
                bridge.setEnabled(!bridge.isEnabled)
            } label: {
                Text("2×")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(bridge.isActive
                                     ? JacketTheme.accent
                                     : (bridge.isEnabled
                                        ? JacketTheme.secondaryText
                                        : JacketTheme.tertiaryText))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        bridge.isActive
                            ? JacketTheme.accent.opacity(0.16)
                            : Color.white.opacity(0.05),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            bridge.isActive
                                ? JacketTheme.accent.opacity(0.35)
                                : Color.white.opacity(0.07),
                            lineWidth: 0.6
                        )
                    }
                    .frame(width: 30, height: 22)
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("网页音频改由 Jacket 升频并独占输出：\n扬声器作静音输入 44.1 kHz → 2× FIR → 耳机 88.2 kHz + Hog\n当前：\(bridge.summary)")

            Menu {
                Button("回到首页") { session.loadHome() }
                Button("重新载入") { session.reload() }
                Divider()
                Button("后退") { session.goBack() }.disabled(!session.canGoBack)
                Button("前进") { session.goForward() }.disabled(!session.canGoForward)
                Divider()
                Menu("切换地区") {
                    ForEach(storefronts, id: \.code) { item in
                        Button(item.name) { session.select(storefront: item.code) }
                    }
                }
                Divider()
                Button("在 Safari 中打开") { session.openInSafari() }
                Button("清除网页数据并重载") { session.resetWebDataAndReload() }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 24, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
        }
        .padding(.horizontal, 18)
        .frame(height: 42)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.07))
                .frame(height: 0.7)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(JacketTheme.tertiaryText)
            TextField("搜索歌曲、专辑、艺人", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .onSubmit { session.search(query) }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .handCursor()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: 224)
        .background(Color.white.opacity(0.06), in: Capsule())
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.7)
        }
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(JacketTheme.accent)
            Text("正在载入 Apple Music…")
                .font(.system(size: 11))
                .foregroundStyle(JacketTheme.secondaryText)
            Button("重新载入") { session.reload() }
                .buttonStyle(.plain)
                .handCursor()
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.tertiaryText)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Loading failed or the web process kept dying: say so instead of leaving a
    /// spinner running forever.
    private func loadFailureView(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(JacketTheme.accentWarm)
            Text("Apple Music 没有加载出来")
                .font(.system(size: 12, weight: .medium))
            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(JacketTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("重新载入") { session.reload() }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                Button("在 Safari 中打开") { session.openInSafari() }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10.5))
                    .foregroundStyle(JacketTheme.tertiaryText)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var regionName: String {
        storefronts.first { $0.code == session.storefront }?.name ?? session.storefront.uppercased()
    }

    private var statusColor: Color {
        switch runtime.statusTone {
        case .ok: return Color(red: 0.38, green: 0.85, blue: 0.62)
        case .busy: return JacketTheme.accent
        case .warning: return JacketTheme.accentWarm
        case .off: return Color.white.opacity(0.25)
        }
    }
}
