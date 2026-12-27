import AppKit
import JacketCore
import SwiftUI

/// The downloader's control room. Everything the blog used to ask for in a
/// terminal — brew, the container service, `container run -L`, 2FA, `go run` —
/// is represented here as five steps, one button and one optional password
/// field. The raw output stays available under "运行日志" for when something
/// really goes wrong.
struct DownloadCenterSheet: View {
    @ObservedObject var downloader: AppleMusicDownloadTool
    @ObservedObject var runtime: AppleMusicRuntime

    @ViewState private var email = ""
    @ViewState private var password = ""
    @ViewState private var code = ""
    @ViewState private var remember = true
    @ViewState private var showsAdvanced = false
    @ViewState private var showsLog = false
    @ViewState private var showsLoginForm = false
    @ViewState private var confirmsRebuild = false

    var body: some View {
        VStack(spacing: 0) {
            header
            tabPicker
            Divider().overlay(Color.white.opacity(0.07))
            Group {
                switch runtime.panelTab {
                case .jobs: jobsTab
                case .environment: environmentTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 486, height: 636)
        .background(JacketTheme.background)
        .onAppear {
            loadStoredCredentials()
            Task { await runtime.refresh() }
        }
        .onChange(of: runtime.rememberedEmail) { _, _ in loadStoredCredentials() }
        .confirmationDialog(
            "重建 wrapper 容器？现有容器会被删除，Apple ID 登录状态保留在 ~/data。",
            isPresented: $confirmsRebuild
        ) {
            Button("删除并重建", role: .destructive) {
                Task { await runtime.rebuildContainer() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(JacketTheme.accent.opacity(0.16))
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(JacketTheme.accent)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Music 下载")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 6) {
                    Circle()
                        .fill(toneColor(runtime.statusTone))
                        .frame(width: 5, height: 5)
                    Text(runtime.statusLabel)
                        .font(.system(size: 9.5))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if runtime.isPreparing {
                ProgressView()
                    .controlSize(.mini)
                    .tint(JacketTheme.accent)
            }

            Button {
                runtime.presentsPanel = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var tabPicker: some View {
        HStack(spacing: 3) {
            ForEach(AppleMusicRuntime.PanelTab.allCases) { tab in
                Button {
                    runtime.panelTab = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(runtime.panelTab == tab ? Color.white : JacketTheme.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            runtime.panelTab == tab ? Color.white.opacity(0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .handCursor()
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - Jobs

    private var jobsTab: some View {
        VStack(spacing: 0) {
            if downloader.jobs.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 25, weight: .light))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Text("还没有下载任务")
                        .font(.system(size: 12, weight: .medium))
                    Text("在 Apple Music 专辑页点右上角「下载」，或点每首歌右侧的 ⤓。\nJacket 会自动准备好容器、登录和下载器。")
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(28)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(downloader.jobs.reversed()) { job in
                            jobRow(job)
                        }
                    }
                    .padding(12)
                }
            }

            Divider().overlay(Color.white.opacity(0.07))
            HStack(spacing: 12) {
                Button("清空已完成") { downloader.clearFinished() }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 9.5))
                    .foregroundStyle(JacketTheme.tertiaryText)
                Button("在访达中打开") { runtime.revealDownloads() }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 9.5))
                    .foregroundStyle(JacketTheme.accent)
                Spacer()
                Text(runtime.toolConfig.saveFolders.first ?? "AM-DL downloads")
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(JacketTheme.tertiaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
    }

    private func jobRow(_ job: AppleMusicDownloadTool.Job) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(job.phase.title)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tint(for: job.phase))
                Text(job.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if job.phase.isBusy {
                    Button("取消") { downloader.cancel(job) }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                } else if case .failed = job.phase {
                    Button("重试") { downloader.retry(job) }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.accent)
                }
            }

            if job.phase == .running {
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(JacketTheme.accent)
                        .scaleEffect(y: 0.7)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(JacketTheme.accent)
                        .scaleEffect(y: 0.7)
                }
            }

            Text(job.url.absoluteString)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(JacketTheme.tertiaryText)
                .lineLimit(1)

            if let step = job.stepText {
                Text(step)
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.accent)
            }
            if !isFailed(job.phase), let last = job.log.last {
                Text(last)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .lineLimit(2)
            }
            if case .failed(let reason) = job.phase {
                Text(reason)
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.accentWarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Environment

    private var environmentTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                statusCard
                actionRow
                if let error = runtime.lastError, !runtime.isPreparing {
                    errorCard(error)
                }
                stepList

                if runtime.isReady, runtime.credentialsPresent, !runtime.isPreparing {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.38, green: 0.85, blue: 0.62))
                        Text("一切就绪。回到 Apple Music 页面，点专辑右上角「下载」或每首歌的 ⤓。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(JacketTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(red: 0.38, green: 0.85, blue: 0.62).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }

                if shouldShowLoginForm {
                    loginCard
                }

                advancedCard
                logCard
            }
            .padding(14)
        }
    }

    private var statusCard: some View {
        VStack(spacing: 0) {
            statusLine(
                "容器服务",
                detail: runtime.serviceRunning ? "运行中" : "未启动",
                ok: runtime.serviceRunning
            )
            statusLine(
                "wrapper 容器",
                detail: runtime.containerRunning
                    ? "运行中 · 端口 \(runtime.toolConfig.manifestPort)"
                    : (runtime.containerExists ? "已创建 · 未运行" : "尚未创建"),
                ok: runtime.containerRunning
            )
            statusLine(
                "Apple ID",
                detail: runtime.credentialsPresent ? runtime.accountLabel : "未登录",
                ok: runtime.credentialsPresent
            )
            statusLine(
                "下载工具",
                detail: runtime.isToolInstalled ? "已就绪" : "尚未获取",
                ok: runtime.isToolInstalled,
                showDivider: false
            )
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.7)
        }
    }

    private func statusLine(_ title: String, detail: String, ok: Bool, showDivider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ok ? Color(red: 0.38, green: 0.85, blue: 0.62) : Color.white.opacity(0.22))
                    .frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 10))
                Spacer()
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundStyle(ok ? JacketTheme.secondaryText : JacketTheme.accentWarm)
                    .lineLimit(1)
            }
            .padding(.vertical, 7)
            if showDivider {
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.6)
            }
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 8) {
            if runtime.isPreparing {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini).tint(JacketTheme.accent)
                    Text(runtime.activeStep?.title ?? "正在准备…")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(JacketTheme.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if runtime.isReady {
                Button("刷新状态") { Task { await runtime.refresh() } }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JacketTheme.secondaryText)
                Spacer()
                if runtime.containerRunning, !downloader.isBusy {
                    Button("停止环境") { Task { await runtime.stopEnvironment() } }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 10))
                        .foregroundStyle(JacketTheme.tertiaryText)
                }
                if runtime.credentialsPresent, !downloader.isBusy {
                    Button(showsLoginForm ? "收起登录" : "重新登录") {
                        showsLoginForm.toggle()
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.accent)
                }
            } else {
                Button {
                    Task { await runtime.prepare() }
                } label: {
                    Text(runtime.lastError == nil ? "一键准备" : "重试准备")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(JacketTheme.accent.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
                .handCursor()
                Spacer()
                Button("刷新状态") { Task { await runtime.refresh() } }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.tertiaryText)
            }

            if !runtime.missingRequiredDependencies.isEmpty {
                Button("安装依赖") { Task { await runtime.installDependencies() } }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JacketTheme.accentWarm)
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(JacketTheme.accentWarm)
                Text("需要处理")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(JacketTheme.accentWarm)
                Spacer()
            }
            Text(message)
                .font(.system(size: 9))
                .foregroundStyle(JacketTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button("重试准备") { Task { await runtime.prepare() } }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(JacketTheme.accent)
                if message.contains("Container") {
                    if runtime.dependencies.first(where: { $0.id == "container" })?.isInstalled == true {
                        Button("更新容器工具") { Task { await runtime.updateContainerTool() } }
                            .buttonStyle(.plain)
                            .handCursor()
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(JacketTheme.accentWarm)
                    } else {
                        Button("安装说明") {
                            if let url = URL(string: "https://github.com/apple/container") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(JacketTheme.accentWarm)
                    }
                }
                Spacer()
                Button("查看日志") { showsLog = true }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 9.5))
                    .foregroundStyle(JacketTheme.tertiaryText)
            }
        }
        .padding(10)
        .background(JacketTheme.accentWarm.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(JacketTheme.accentWarm.opacity(0.18), lineWidth: 0.7)
        }
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(runtime.steps.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .top, spacing: 8) {
                    stepIndicator(step.state, index: index + 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(step.state == .pending ? JacketTheme.tertiaryText : Color.white)
                        Text(step.detail)
                            .font(.system(size: 8.5))
                            .foregroundStyle(
                                step.state == .failed ? JacketTheme.accentWarm : JacketTheme.tertiaryText
                            )
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func stepIndicator(_ state: AMRuntimeStep.State, index: Int) -> some View {
        switch state {
        case .active:
            ProgressView()
                .controlSize(.mini)
                .tint(JacketTheme.accent)
                .frame(width: 13, height: 13)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color(red: 0.38, green: 0.85, blue: 0.62))
                .frame(width: 13, height: 13)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(JacketTheme.accentWarm)
                .frame(width: 13, height: 13)
        case .pending:
            Text("\(index)")
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .foregroundStyle(JacketTheme.tertiaryText)
                .frame(width: 13, height: 13)
                .background(Color.white.opacity(0.07), in: Circle())
        }
    }

    // MARK: - Login

    private var shouldShowLoginForm: Bool {
        !runtime.credentialsPresent
            || showsLoginForm
            || runtime.session == .signingIn
            || runtime.session == .awaitingTwoFactor
            || (runtime.loginError?.isEmpty == false)
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 11))
                    .foregroundStyle(JacketTheme.accent)
                Text(runtime.credentialsPresent ? "重新登录 Apple ID" : "登录 Apple ID")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
            }

            if runtime.session == .awaitingTwoFactor || runtime.session == .signingIn {
                Text("Apple 会把 6 位验证码推送到你的 iPhone / Mac。收到后填在下面，Jacket 会把它交给 wrapper。")
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    TextField("6 位验证码", text: $code)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    Button("提交验证码") {
                        runtime.submitTwoFactor(code)
                        code = ""
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(JacketTheme.accent.opacity(0.9), in: Capsule())
                }
                HStack {
                    ProgressView().controlSize(.mini).tint(JacketTheme.accent)
                    Text(runtime.twoFactorSubmitted
                         ? "已提交验证码，等待 Apple 确认…"
                         : (runtime.session == .awaitingTwoFactor
                            ? "Apple 需要双重认证，填入 6 位验证码"
                            : "正在登录，收到验证码后填入即可"))
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.secondaryText)
                    Spacer()
                    Button("取消登录") { runtime.cancelSignIn() }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                }
            } else {
                Text("账号密码只用于在 wrapper 容器里建立 Apple Music 会话，不会上传到任何服务器。")
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("Apple ID 邮箱", text: $email)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                SecureField("密码", text: $password)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                Toggle("记住密码（存入系统钥匙串）", isOn: $remember)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.secondaryText)

                HStack(spacing: 8) {
                    Button {
                        Task {
                            await runtime.signIn(email: email, password: password, remember: remember)
                            password = ""
                        }
                    } label: {
                        Text(runtime.credentialsPresent ? "重新登录" : "登录并连接")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(
                                (email.isEmpty || password.isEmpty)
                                    ? JacketTheme.accent.opacity(0.35)
                                    : JacketTheme.accent.opacity(0.9),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .disabled(email.isEmpty || password.isEmpty)

                    if runtime.credentialsPresent {
                        Text("当前：\(runtime.accountLabel)")
                            .font(.system(size: 9))
                            .foregroundStyle(JacketTheme.tertiaryText)
                            .lineLimit(1)
                    }
                }

                if let error = runtime.loginError, !error.isEmpty {
                    Text(error)
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.accentWarm)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(JacketTheme.accent.opacity(0.18), lineWidth: 0.7)
        }
    }

    // MARK: - Advanced

    private var advancedCard: some View {
        DisclosureGroup(isExpanded: $showsAdvanced) {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("下载工具目录")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    HStack(spacing: 6) {
                        Text(runtime.toolDirectory.path)
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(JacketTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer(minLength: 4)
                        Button("更换…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            panel.message = "选择 apple-music-downloader 目录（里面要有 main.go 和 config.yaml）"
                            panel.prompt = "使用此目录"
                            panel.directoryURL = runtime.toolDirectory
                            if panel.runModal() == .OK, let url = panel.url {
                                runtime.chooseToolDirectory(url)
                                downloader.directoryPath = url.path
                            }
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.accent)
                        Button("打开") { runtime.revealToolDirectory() }
                            .buttonStyle(.plain)
                            .handCursor()
                            .font(.system(size: 9))
                            .foregroundStyle(JacketTheme.tertiaryText)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("wrapper 镜像 · 需固定 @sha256 摘要 · 独立会话目录")
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    TextField("镜像地址", text: $runtime.imageReference)
                        .textFieldStyle(.plain)
                        .font(.system(size: 9, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }

                Toggle("任务结束后停止容器", isOn: $runtime.autoStopAfterQueue)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 9.5))
                Toggle("退出 Jacket 时停止容器", isOn: $runtime.stopOnQuit)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 9.5))

                HStack {
                    Text("端口 \(runtime.toolConfig.manifestPort) · \(runtime.toolConfig.decryptPort)（来自 config.yaml）")
                        .font(.system(size: 8.5))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    Spacer()
                    Button("重建容器") { confirmsRebuild = true }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.accentWarm)
                }

                if runtime.toolConfig.mediaUserToken.count < 50 {
                    Text("提示：config.yaml 里的 media-user-token 为空时，歌词与 AAC 可能缺失；ALAC 下载不受影响。")
                        .font(.system(size: 8.5))
                        .foregroundStyle(JacketTheme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 9))
                Text("高级")
                    .font(.system(size: 10, weight: .medium))
                Spacer()
            }
            .foregroundStyle(JacketTheme.secondaryText)
        }
    }

    // MARK: - Log

    private var logCard: some View {
        DisclosureGroup(isExpanded: $showsLog) {
            VStack(alignment: .leading, spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(verbatim: runtime.log.suffix(160).joined(separator: "\n"))
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(JacketTheme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id("log-bottom")
                    }
                    .frame(height: 148)
                    .padding(7)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: runtime.log.count) { _, _ in
                        withAnimation(.linear(duration: 0.12)) {
                            proxy.scrollTo("log-bottom", anchor: .bottom)
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button("复制全部") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(runtime.log.joined(separator: "\n"), forType: .string)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .font(.system(size: 9))
                    .foregroundStyle(JacketTheme.accent)
                    Button("清空") { runtime.clearLog() }
                        .buttonStyle(.plain)
                        .handCursor()
                        .font(.system(size: 9))
                        .foregroundStyle(JacketTheme.tertiaryText)
                    Spacer()
                    Text("\(runtime.log.count) 行")
                        .font(.system(size: 8.5))
                        .foregroundStyle(JacketTheme.tertiaryText)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "terminal")
                    .font(.system(size: 9))
                Text("运行日志")
                    .font(.system(size: 10, weight: .medium))
                Spacer()
            }
            .foregroundStyle(JacketTheme.secondaryText)
        }
    }

    // MARK: - Helpers

    private func loadStoredCredentials() {
        if email.isEmpty {
            email = runtime.rememberedEmail ?? ""
        }
        if password.isEmpty {
            password = runtime.storedPassword() ?? ""
        }
        remember = runtime.rememberPassword
    }

    private func toneColor(_ tone: AppleMusicRuntime.StatusTone) -> Color {
        switch tone {
        case .ok: return Color(red: 0.38, green: 0.85, blue: 0.62)
        case .busy: return JacketTheme.accent
        case .warning: return JacketTheme.accentWarm
        case .off: return Color.white.opacity(0.25)
        }
    }

    private func isFailed(_ phase: AppleMusicDownloadTool.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    private func tint(for phase: AppleMusicDownloadTool.Phase) -> Color {
        switch phase {
        case .queued, .preparing, .waitingForLogin, .checking: return JacketTheme.secondaryText
        case .running: return JacketTheme.accent
        case .finished: return Color(red: 0.38, green: 0.85, blue: 0.62)
        case .failed: return JacketTheme.accentWarm
        }
    }
}
