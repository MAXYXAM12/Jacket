import AppKit
import Combine
import Darwin
import Foundation
import Security

// MARK: - Configuration

/// Everything the wrapper / downloader needs that also lives in `config.yaml`.
/// Jacket reads it (rather than duplicating the values) so a container created
/// by the app talks to exactly the ports the tool dials.
public struct AMDownloaderConfig: Equatable, Sendable {
    public var manifestPort: Int = 20020
    public var decryptPort: Int = 10020
    public var saveFolders: [String] = ["AM-DL downloads", "AM-DL-Atmos downloads", "AM-DL-AAC downloads"]
    public var storefront: String = "cn"
    public var mediaUserToken: String = ""

    public init() {}

    public static func read(from directory: URL) -> AMDownloaderConfig {
        var config = AMDownloaderConfig()
        guard let text = try? String(contentsOf: directory.appendingPathComponent("config.yaml"), encoding: .utf8) else {
            return config
        }
        func value(_ key: String) -> String? {
            for line in text.split(separator: "\n") where line.hasPrefix("\(key):") {
                var raw = line.dropFirst(key.count + 1)
                raw = raw.split(separator: "#").first ?? raw
                return raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            }
            return nil
        }
        func port(_ key: String) -> Int? {
            guard let raw = value(key) else { return nil }
            let parts = raw.split(separator: ":")
            return parts.count >= 2 ? Int(parts[1]) : Int(raw)
        }
        if let parsed = port("get-m3u8-port") { config.manifestPort = parsed }
        if let parsed = port("decrypt-m3u8-port") { config.decryptPort = parsed }
        var folders: [String] = []
        for key in ["alac-save-folder", "atmos-save-folder", "aac-save-folder"] {
            if let folder = value(key), !folder.isEmpty { folders.append(folder) }
        }
        if !folders.isEmpty { config.saveFolders = folders }
        if let storefront = value("storefront"), !storefront.isEmpty { config.storefront = storefront }
        config.mediaUserToken = value("media-user-token") ?? ""
        return config
    }
}

public struct AMRuntimeDependency: Identifiable, Equatable, Sendable {
    public enum Role: Sendable { case required, optional }
    public let id: String
    public let title: String
    public let command: String
    public let role: Role
    public let hint: String
    public var path: String?

    public var isInstalled: Bool { path != nil }
}

public struct AMRuntimeStep: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case pending, active, done, failed }
    public let id: String
    public var title: String
    public var detail: String
    public var state: State
}

// MARK: - Runtime

/// Owns the whole "terminal side" of Apple Music downloading: Homebrew
/// dependencies, the apple-music-downloader checkout, the `container` service,
/// the wrapper container, the Apple ID login (including 2FA) and the teardown.
///
/// Nothing here is exposed as a command line. The UI only ever sees `steps`,
/// `statusLabel` and the collapsible log, so a first run is a single click.
@MainActor
public final class AppleMusicRuntime: ObservableObject {
    public enum Stage: Equatable {
        case idle
        case preparing
        case ready
        case failed
    }

    public enum SessionState: Equatable {
        case idle
        case signingIn
        case awaitingTwoFactor
        case failed(String)
    }

    public enum PanelTab: String, CaseIterable, Identifiable {
        case jobs = "任务"
        case environment = "环境"
        public var id: String { rawValue }
    }

    public enum StatusTone { case ok, busy, warning, off }

    // MARK: Published state

    @Published public private(set) var stage: Stage = .idle
    @Published public private(set) var steps: [AMRuntimeStep] = AppleMusicRuntime.makeSteps()
    @Published public private(set) var log: [String] = []
    @Published public private(set) var isPreparing = false
    @Published public private(set) var isInstalling = false
    @Published public private(set) var isReady = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var dependencies: [AMRuntimeDependency] = []
    @Published public private(set) var toolConfig = AMDownloaderConfig()
    @Published public private(set) var serviceRunning = false
    @Published public private(set) var containerExists = false
    @Published public private(set) var containerRunning = false
    @Published public private(set) var wrapperListening = false
    @Published public private(set) var credentialsPresent = false
    @Published public private(set) var session: SessionState = .idle
    @Published public private(set) var loginError: String?
    @Published public private(set) var twoFactorSubmitted = false

    /// UI presentation. The panel is a sheet owned by the Apple Music pane.
    @Published public var presentsPanel = false
    @Published public var panelTab: PanelTab = .jobs

    // MARK: Settings

    @Published public var toolDirectoryPath: String {
        didSet {
            defaults.set(toolDirectoryPath, forKey: Keys.toolDirectory)
            refreshToolConfig()
        }
    }

    @Published public var imageReference: String {
        didSet { defaults.set(imageReference, forKey: Keys.image) }
    }

    @Published public var containerName: String {
        didSet { defaults.set(containerName, forKey: Keys.containerName) }
    }

    @Published public var autoStopAfterQueue: Bool {
        didSet { defaults.set(autoStopAfterQueue, forKey: Keys.autoStop) }
    }

    @Published public var stopOnQuit: Bool {
        didSet { defaults.set(stopOnQuit, forKey: Keys.stopOnQuit) }
    }

    @Published public var rememberPassword: Bool {
        didSet { defaults.set(rememberPassword, forKey: Keys.remember) }
    }

    // MARK: Callbacks

    /// Fired when the environment becomes usable (service + container + login).
    /// The download queue uses it to resume a job that was waiting for login.
    public var onReady: (() -> Void)?

    // MARK: Private

    private enum Keys {
        static let toolDirectory = "appleMusic.toolPath"
        static let image = "appleMusic.wrapperImage"
        static let containerName = "appleMusic.privateContainer"
        static let autoStop = "appleMusic.autoStopAfterQueue"
        static let stopOnQuit = "appleMusic.stopOnQuit"
        static let remember = "appleMusic.rememberPassword"
        static let account = "appleMusic.accountEmail"
    }

    private static let repository = "https://github.com/zhaarey/apple-music-downloader.git"
    private static let defaultToolDirectory = "~/apple-music-downloader"
    private static let sourceRevision = "792a43514e8d37fc360fdeb33529fde342ed1e95"
    private static let defaultImage = "ghcr.io/itouakirai/wrapper@sha256:c360064203d6f2ed1d2c04972bbe72dd0b8ba9e41cc952a4be14d132173bf884"
    private var containerData: URL { runtimeDirectory.appendingPathComponent("ContainerData",isDirectory:true) }
    private func preparePrivateMount() -> Bool {
        guard imageReference.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9./_:-]*@sha256:[a-f0-9]{64}$"#,options:.regularExpression) != nil else { return false }
        do {
            try fileManager.createDirectory(at:containerData,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            guard try containerData.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { return false }
            try fileManager.setAttributes([.posixPermissions:0o700],ofItemAtPath:containerData.path)
            return true
        } catch { return false }
    }

    private let defaults: UserDefaults
    private let fileManager = FileManager.default
    private var currentProcess: Process?
    private var signingInProcess: Process?
    private var loginCancelled = false
    private var redactions: [String] = []
    private var twoFactorCode: String?

    private var home: URL { fileManager.homeDirectoryForCurrentUser }
    private var applicationSupport: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
    }
    private var runtimeDirectory: URL {
        applicationSupport.appendingPathComponent(JacketAppVariant.applicationSupportName, isDirectory: true)
    }
    private var twoFactorFile: URL { containerData.appendingPathComponent("2fa.txt") }
    private var androidDataDirectory: URL {
        containerData.appendingPathComponent("data/com.apple.android.music", isDirectory: true)
    }

    // MARK: Init

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        toolDirectoryPath = defaults.string(forKey: Keys.toolDirectory) ?? Self.defaultToolDirectory
        let stored = defaults.string(forKey: Keys.image)
        imageReference = stored == "ghcr-pull.ygxz.in/itouakirai/wrapper:arm" ? Self.defaultImage : stored ?? Self.defaultImage
        containerName = defaults.string(forKey: Keys.containerName) ?? "jacket-private-v1"
        autoStopAfterQueue = defaults.object(forKey: Keys.autoStop) as? Bool ?? true
        stopOnQuit = defaults.object(forKey: Keys.stopOnQuit) as? Bool ?? true
        rememberPassword = defaults.object(forKey: Keys.remember) as? Bool ?? true
        refreshToolConfig()
        refreshSession()
    }

    // MARK: Derived state

    public var toolDirectory: URL {
        let expanded = (toolDirectoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    public var mainGo: URL { toolDirectory.appendingPathComponent("main.go") }
    public var isToolInstalled: Bool { fileManager.fileExists(atPath: mainGo.path) }

    /// Compiled once per source revision: `go run` recompiles on every job and
    /// leaves a child process that is hard to cancel, while this binary starts
    /// instantly and dies with a single signal.
    public var downloaderExecutable: URL { toolDirectory.appendingPathComponent(".jacket-amdl") }

    public var missingRequiredDependencies: [AMRuntimeDependency] {
        dependencies.filter { $0.role == .required && !$0.isInstalled }
    }

    public var rememberedEmail: String? {
        defaults.string(forKey: Keys.account)
    }

    public var activeStep: AMRuntimeStep? {
        steps.first { $0.state == .active }
    }

    public var statusLabel: String {
        if isInstalling { return "正在安装依赖…" }
        if isPreparing { return activeStep?.title ?? "正在准备下载环境…" }
        if session == .awaitingTwoFactor { return "等待 Apple 验证码" }
        if session == .signingIn { return "正在登录 Apple ID…" }
        if case .failed = session { return "Apple ID 登录失败" }
        if !serviceRunning { return "容器服务未启动" }
        if !containerExists { return "尚未创建 wrapper 容器" }
        if !containerRunning { return "环境已休眠 · 下次自动启动" }
        if !wrapperListening { return "wrapper 正在启动" }
        if !credentialsPresent { return "未登录 Apple ID" }
        if !isReady { return "下载环境未就绪" }
        return "下载环境就绪"
    }

    public var statusTone: StatusTone {
        if isPreparing || isInstalling || session == .signingIn || session == .awaitingTwoFactor {
            return .busy
        }
        if case .failed = session { return .warning }
        if containerExists, !containerRunning, serviceRunning, credentialsPresent {
            return .off
        }
        if !isReady || !credentialsPresent { return .warning }
        return .ok
    }

    public var accountLabel: String {
        if let email = rememberedEmail, !email.isEmpty { return email }
        return credentialsPresent ? "已登录" : "未登录"
    }

    public var needsAttention: Bool { !isReady || !credentialsPresent }

    public var canDownload: Bool { isReady && credentialsPresent }

    // MARK: - Public actions

    public func presentPanel(tab: PanelTab) {
        panelTab = tab
        presentsPanel = true
    }

    /// Lightweight status probe: never starts anything, safe on sheet open.
    public func refresh() async {
        refreshDependencies()
        refreshToolConfig()
        refreshSession()
        serviceRunning = await probeService()
        containerExists = false
        containerRunning = false
        if serviceRunning, let container = locate("container") {
            let all = await run(container, ["ls", "-a", "-q"], record: false)
            let names = all.output.split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            containerExists = names.contains(containerName)
            if containerExists {
                let running = await run(container, ["ls", "-q"], record: false)
                let runningNames = running.output.split(separator: "\n").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                containerRunning = runningNames.contains(containerName)
            }
        }
        wrapperListening = containerRunning
            && portOpen(toolConfig.manifestPort)
            && portOpen(toolConfig.decryptPort)
        isReady = serviceRunning && containerRunning && wrapperListening
        if isReady { stage = .ready }
        rebuildStepsFromStatus()
    }

    /// The one-click setup. Idempotent and safe to call before every download.
    public func prepare() async {
        if isPreparing {
            var waited = 0.0
            while isPreparing, waited < 600 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                waited += 0.3
            }
            return
        }
        guard !isPreparing else { return }
        guard preparePrivateMount() else { fail("请确认镜像使用 @sha256 摘要并检查专用目录权限。"); return }
        isPreparing = true
        lastError = nil
        stage = .preparing
        steps = Self.makeSteps()
        log.removeAll(keepingCapacity: true)
        append("准备下载环境")
        defer { isPreparing = false }

        // 1. Dependencies ---------------------------------------------------
        setStep("dependencies", state: .active, detail: "正在检查…")
        refreshDependencies()
        if !missingRequiredDependencies.isEmpty {
            let names = missingRequiredDependencies.map(\.title).joined(separator: "、")
            setStep("dependencies", state: .failed, detail: "缺少 \(names)")
            fail("缺少 \(names)。点「安装依赖」由 Jacket 自动装好。")
            return
        }
        setStep("dependencies", state: .done, detail: "已就绪")

        // 2. Downloader checkout -------------------------------------------
        setStep("tool", state: .active, detail: "正在检查…")
        if !isToolInstalled {
            setStep("tool", state: .active, detail: "正在获取 apple-music-downloader…")
            guard await cloneDownloader() else { return }
        }
        ensureConfigDefaults()
        refreshToolConfig()
        guard isToolInstalled else {
            setStep("tool", state: .failed, detail: "目录里没有 main.go")
            fail("下载工具目录不可用：\(toolDirectory.path)")
            return
        }
        if !(await buildDownloaderIfNeeded()) {
            append("编译缓存失败，下载时会退回 go run")
        }
        setStep("tool", state: .done, detail: toolDirectory.path)

        // 3. Container service ---------------------------------------------
        setStep("service", state: .active, detail: "正在启动 Apple Container 服务…")
        guard await startService() else { return }
        setStep("service", state: .done, detail: "运行中")

        // 4. Wrapper container ---------------------------------------------
        setStep("container", state: .active, detail: "正在准备 wrapper 容器…")
        guard await ensureContainerRunning() else { return }
        setStep("container", state: .done, detail: "\(containerName) · 端口 \(toolConfig.manifestPort)/\(toolConfig.decryptPort)")

        // 5. Apple ID ------------------------------------------------------
        refreshSession()
        if credentialsPresent {
            setStep("login", state: .done, detail: accountLabel)
        } else {
            setStep("login", state: .pending, detail: "尚未登录 Apple ID")
            presentPanel(tab: .environment)
        }

        isReady = serviceRunning && containerRunning && wrapperListening
        if isReady {
            stage = .ready
            append("下载环境就绪")
            onReady?()
        } else {
            fail("wrapper 没有开始监听端口。可以点「查看日志」确认原因。")
        }
    }

    /// Installs whatever is missing through Homebrew. Apple's `container`
    /// package needs root, so a failed plain install is retried through the
    /// system administrator prompt instead of asking for a terminal.
    public func installDependencies() async {
        guard !isInstalling else { return }
        isInstalling = true
        defer { isInstalling = false }
        lastError = nil
        append("安装依赖")

        guard let brew = locate("brew") else {
            fail("找不到 Homebrew。请先安装 Homebrew（brew.sh），再回来点「准备」。")
            return
        }

        let missingCommands = dependencies
            .filter { !$0.isInstalled && $0.id != "container" }
            .map(\.command)
        if !missingCommands.isEmpty {
            append("brew install \(missingCommands.joined(separator: " "))")
            _ = await run(brew, ["install"] + missingCommands, timeout: 1_800)
        }

        if locate("container") == nil {
            append("brew install container")
            _ = await run(brew, ["install", "container"], timeout: 1_800)
        }

        refreshDependencies()
        if !missingRequiredDependencies.isEmpty {
            let names = missingRequiredDependencies.map(\.title).joined(separator: "、")
            fail("仍缺少 \(names)。Apple Container 是系统级组件，若 Homebrew 需要管理员授权，请在弹出的安装器中完成；也可以点「安装说明」查看官方步骤。")
        } else {
            append("依赖安装完成")
            await prepare()
        }
    }

    /// Apple ID sign-in. The password reaches the wrapper through a 0600 env
    /// file (never as an argument), and the 2FA code through `ContainerData/2fa.txt`, which
    /// is exactly the channel the wrapper documents.
    public func signIn(email: String, password: String, remember: Bool) async {
        guard preparePrivateMount(), !email.contains(where: \.isNewline), !password.contains(where: \.isNewline) else { loginError = "请检查固定镜像、专用目录与登录信息。"; return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty else {
            loginError = "请输入 Apple ID 和密码"
            return
        }
        guard let container = locate("container") else {
            loginError = "找不到 container 命令"
            return
        }
        guard isToolInstalled else {
            loginError = "还没有准备好 apple-music-downloader"
            return
        }

        loginError = nil
        session = .signingIn
        twoFactorSubmitted = false
        loginCancelled = false
        redactions = [password]
        let hadCredentials = credentialsPresent
        append("登录 Apple ID · \(email)")
        defaults.set(email, forKey: Keys.account)
        rememberPassword = remember
        if remember {
            Keychain.save(password: password, account: email)
        } else {
            Keychain.delete(account: email)
        }

        // The long-running wrapper and the login container share the mounted
        // session directory; stopping the former avoids two processes touching the same
        // Apple Music session.
        if containerRunning {
            _ = await run(container, ["stop", containerName], timeout: 60)
            containerRunning = false
            wrapperListening = false
            isReady = false
        }
        if !serviceRunning {
            guard await startService() else {
                session = .failed(lastError ?? "容器服务未启动")
                return
            }
        }
        _ = await run(container, ["delete", "--force", "\(containerName)-login"], record: false)

        let envURL = writeLoginEnvironment(email: email, password: password)
        let scriptURL = writeLoginScript()
        defer {
            try? fileManager.removeItem(at: envURL)
            try? fileManager.removeItem(at: scriptURL)
            redactions = []
        }

        let scriptPath = "/app/rootfs/data/" + scriptURL.lastPathComponent
        let arguments = [
            "run", "--rm",
            "--name", "\(containerName)-login",
            "--platform", "linux/arm64",
            "--env-file", envURL.path,
            "-v", "\(containerData.path):/app/rootfs/data",
            "--entrypoint", "bash",
            imageReference,
            scriptPath
        ]

        append("启动登录容器…")
        let result = await run(
            container,
            arguments,
            timeout: 900,
            onLine: { [weak self] line in
                self?.inspectLoginLine(line)
            },
            storeAsLoginProcess: true
        )

        let tail = tailLines(result.output, count: 4)
        if loginCancelled {
            session = .idle
            twoFactorSubmitted = false
            return
        }
        let succeeded = result.status == 0
            && !result.launchError
            && (credentialsPresent || hadCredentials)
        if succeeded {
            clearTwoFactorFile()
            refreshSession()
            session = .idle
            twoFactorSubmitted = false
            append("Apple ID 登录成功")
            setStep("login", state: .done, detail: "已登录 \(email)")
            // Recreate the serving container so the fresh session is used.
            if await ensureContainerRunning() {
                isReady = serviceRunning && containerRunning && wrapperListening
                stage = isReady ? .ready : .failed
                if isReady {
                    if presentsPanel { panelTab = .jobs }
                    onReady?()
                }
            }
        } else {
            let reason: String
            if result.status == 0 && !result.launchError {
                reason = "登录流程结束，但没有写入 Apple Music 凭据。请重新登录并完成双重认证。"
            } else {
                reason = tail.isEmpty ? "登录容器退出码 \(result.status)" : tail
            }
            session = .failed(reason)
            loginError = reason
            twoFactorSubmitted = false
            append("登录失败：\(reason)")
        }
    }

    public func submitTwoFactor(_ code: String) {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        do {
            try Data(code.utf8).write(to: twoFactorFile, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: twoFactorFile.path)
            twoFactorCode = code
            session = .awaitingTwoFactor
            twoFactorSubmitted = true
            append("已提交验证码，等待 Apple 确认…")
        } catch {
            loginError = "无法写入验证码文件：\(error.localizedDescription)"
        }
    }

    public func storedPassword(for email: String? = nil) -> String? {
        let account = email ?? rememberedEmail
        guard let account, !account.isEmpty else { return nil }
        return Keychain.password(account: account)
    }

    public func cancelSignIn() {
        loginCancelled = true
        signingInProcess?.terminate()
        signingInProcess = nil
        clearTwoFactorFile()
        session = .idle
        twoFactorSubmitted = false
        append("已取消登录")
    }

    public func stopEnvironment() async {
        guard let container = locate("container") else { return }
        if containerRunning {
            append("停止 \(containerName)")
            _ = await run(container, ["stop", containerName], timeout: 60)
        }
        containerRunning = false
        wrapperListening = false
        isReady = false
        stage = .idle
        rebuildStepsFromStatus()
    }

    public func rebuildContainer() async {
        guard let container = locate("container") else { return }
        append("重建 \(containerName)")
        _ = await run(container, ["stop", containerName], timeout: 60)
        _ = await run(container, ["delete", "--force", containerName], timeout: 60)
        containerExists = false
        containerRunning = false
        wrapperListening = false
        isReady = false
        await prepare()
    }

    /// Called by the queue when it drains. Stopping the container is the
    /// documented habit after downloading, and keeps the VM from staying up.
    public func sleepIfIdle() async {
        guard autoStopAfterQueue, containerRunning else { return }
        await stopEnvironment()
        append("任务结束，wrapper 已停止")
    }

    /// Quitting Jacket terminates the login process and (by default) stops the
    /// container. `container stop` is fire-and-forget because the app is already
    /// on its way out.
    public func shutdown() {
        currentProcess?.terminate()
        signingInProcess?.terminate()
        currentProcess = nil
        signingInProcess = nil
        clearTwoFactorFile()
        guard stopOnQuit, containerRunning, let container = locate("container") else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: container)
        process.arguments = ["stop", containerName]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try? process.run()
    }

    public func chooseToolDirectory(_ url: URL) {
        toolDirectoryPath = url.path
        refreshToolConfig()
    }

    public func revealToolDirectory() {
        let folder = isToolInstalled ? toolDirectory : home
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    public func revealDownloads() {
        let folder = toolConfig.saveFolders.first
            .map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : toolDirectory.appendingPathComponent($0, isDirectory: true) }
            ?? toolDirectory
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    public func clearLog() {
        log.removeAll(keepingCapacity: true)
    }

    public func refreshToolConfig() {
        toolConfig = AMDownloaderConfig.read(from: toolDirectory)
    }

    public func refreshSession() {
        let files = androidDataDirectory.appendingPathComponent("files", isDirectory: true)
        let markers = ["IC-Info.sids", "adi.pb"]
        credentialsPresent = markers.contains {
            let path = files.appendingPathComponent($0).path
            guard let attributes = try? fileManager.attributesOfItem(atPath: path) else { return false }
            return (attributes[.size] as? Int ?? 0) > 0
        }
    }

    // MARK: - Preparation internals

    private func cloneDownloader() async -> Bool {
        guard let git = locate("git") else {
            setStep("tool", state: .failed, detail: "找不到 git")
            fail("找不到 git，无法获取 apple-music-downloader。")
            return false
        }
        if fileManager.fileExists(atPath: toolDirectory.path),
           let contents = try? fileManager.contentsOfDirectory(atPath: toolDirectory.path),
           !contents.isEmpty {
            setStep("tool", state: .failed, detail: "目录非空且没有 main.go")
            fail("\(toolDirectory.path) 已存在但没有 main.go。请在「环境 → 高级」里换一个空目录。")
            return false
        }
        try? fileManager.createDirectory(
            at: toolDirectory.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        append("git clone \(Self.repository)")
        let result = await run(
            git,
            ["clone", "--no-checkout", Self.repository, toolDirectory.path],
            timeout: 600
        )
        guard result.status == 0 else { return false }
        let checkout = await run(git, ["checkout","--detach",Self.sourceRevision], cwd:toolDirectory, timeout:120)
        return checkout.status == 0 && isToolInstalled
    }

    private func buildDownloaderIfNeeded() async -> Bool {
        let binary = downloaderExecutable
        let binaryDate = (try? binary.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        if fileManager.isExecutableFile(atPath: binary.path), let binaryDate {
            let sources = ["main.go", "go.mod", "go.sum"].compactMap { name -> Date? in
                let url = toolDirectory.appendingPathComponent(name)
                return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate
            }
            if sources.allSatisfy({ $0 <= binaryDate }) {
                return true
            }
        }
        guard let go = locate("go") else { return false }
        setStep("tool", state: .active, detail: "正在编译下载器…")
        append("go build -o .jacket-amdl main.go")
        let result = await run(
            go,
            ["build", "-o", binary.path, "main.go"],
            cwd: toolDirectory,
            timeout: 900
        )
        return result.status == 0 && fileManager.isExecutableFile(atPath: binary.path)
    }

    private func startService() async -> Bool {        guard let container = locate("container") else {
            setStep("service", state: .failed, detail: "找不到 container")
            fail("找不到 Apple Container 命令。点「安装依赖」安装它。")
            return false
        }
        if await probeService() {
            serviceRunning = true
            return true
        }

        let kernels = (try? fileManager.contentsOfDirectory(
            atPath: home.appendingPathComponent("Library/Application Support/com.apple.container/kernels").path
        )) ?? []
        let hasKernel = kernels.contains {
            $0.hasSuffix(".bin") || $0.hasPrefix("default.kernel") || $0.hasPrefix("vmlinux-")
        }
        var arguments = ["system", "start"]
        arguments.append(hasKernel ? "--disable-kernel-install" : "--enable-kernel-install")
        append("container \(arguments.joined(separator: " "))")
        let start = await run(container, arguments, timeout: 240)

        for attempt in 0..<45 {
            if await probeService() {
                serviceRunning = true
                append("容器服务已启动")
                return true
            }
            if attempt == 8 { setStep("service", state: .active, detail: "仍在启动容器服务…") }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        serviceRunning = false
        setStep("service", state: .failed, detail: "启动超时")
        let detail = tailLines(start.output, count: 4)
        fail("""
        Apple Container 服务没有启动。
        \(detail.isEmpty ? "没有可用的启动输出。" : detail)
        若反复出现，请点下面的「更新容器工具」再试；新系统通常需要更新版容器工具。
        """)
        return false
    }

    /// Repairs the “service will not register” case by running Apple's own
    /// updater, then re-running the whole preparation. Requires the system
    /// administrator prompt, which is unavoidable for a pkg install.
    public func updateContainerTool() async {
        guard let script = locate("update-container.sh") else {
            fail("找不到 update-container.sh，请重新安装 Apple Container 后再试。")
            return
        }
        lastError = nil
        append("更新 Apple Container（需要管理员授权）…")
        let command = "\(script) -f"
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let result = await run(
            "/usr/bin/osascript",
            ["-e", "do shell script \"\(command)\" with administrator privileges"],
            timeout: 1_800
        )
        guard result.status == 0 else {
            fail("更新 Apple Container 失败：\n\(tailLines(result.output, count: 3))")
            return
        }
        append("Apple Container 已更新，重新准备…")
        refreshDependencies()
        await prepare()
    }

    private func ensureContainerRunning() async -> Bool {
        guard let container = locate("container") else { return false }
        if !serviceRunning {
            guard await startService() else { return false }
        }
        refreshToolConfig()

        let list = await run(container, ["ls", "-a", "-q"], record: false)
        let names = list.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        containerExists = names.contains(containerName)

        if !containerExists {
            let images = await run(container, ["image", "ls", "-q"], record: false)
            let imageNames = images.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            if !imageNames.contains(where: { $0 == imageReference || $0.hasPrefix(imageReference + "@") }) {
                append("首次需要下载 wrapper 镜像（约 1–2 GB）")
                setStep("container", state: .active, detail: "正在下载 wrapper 镜像…")
                let pull = await run(
                    container,
                    ["image", "pull", "--progress", "plain", imageReference],
                    timeout: nil
                )
                guard pull.status == 0 else {
                    setStep("container", state: .failed, detail: "镜像下载失败")
                    fail("下载 wrapper 镜像失败。检查网络后重试。\n\(tailLines(pull.output, count: 3))")
                    return false
                }
            }

            append("创建容器 \(containerName)")
            setStep("container", state: .active, detail: "正在创建容器…")
            let createArguments = [
                "create",
                "--name", containerName,
                "--platform", "linux/arm64",
                "-v", "\(containerData.path):/app/rootfs/data",
                "-p", "127.0.0.1:\(toolConfig.decryptPort):10020",
                "-p", "127.0.0.1:\(toolConfig.manifestPort):\(toolConfig.manifestPort)",
                "-e", "args=-M \(toolConfig.manifestPort) -H 0.0.0.0",
                imageReference
            ]
            let create = await run(container, createArguments, timeout: 180)
            guard create.status == 0 else {
                setStep("container", state: .failed, detail: "创建失败")
                fail("创建 wrapper 容器失败：\(tailLines(create.output, count: 3))")
                return false
            }
            containerExists = true
        }

        let running = await run(container, ["ls", "-q"], record: false)
        let runningNames = running.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if !runningNames.contains(containerName) {
            append("启动容器 \(containerName)")
            setStep("container", state: .active, detail: "正在启动容器…")
            let start = await run(container, ["start", containerName], timeout: 180)
            guard start.status == 0 else {
                setStep("container", state: .failed, detail: "启动失败")
                fail("启动 wrapper 容器失败：\(tailLines(start.output, count: 3))")
                return false
            }
        }
        containerRunning = true

        setStep("container", state: .active, detail: "等待 wrapper 监听端口…")
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline {
            let manifest = portOpen(toolConfig.manifestPort)
            let decrypt = portOpen(toolConfig.decryptPort)
            if manifest && decrypt {
                wrapperListening = true
                return true
            }
            // If the container died, report the tail instead of polling forever.
            if let container = locate("container") {
                let alive = await run(container, ["ls", "-q"], record: false)
                if !alive.output.contains(containerName) {
                    containerRunning = false
                    wrapperListening = false
                    setStep("container", state: .failed, detail: "容器已退出")
                    let logs = await fetchContainerLogs(container, lines: 12)
                    fail("wrapper 容器启动后退出了。\n\(logs)")
                    return false
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        wrapperListening = false
        setStep("container", state: .failed, detail: "端口未监听")
        fail("wrapper 没有在 150 秒内监听 \(toolConfig.manifestPort)/\(toolConfig.decryptPort)。")
        return false
    }

    private func probeService() async -> Bool {
        guard let container = locate("container") else { return false }
        // `container system status` is unreliable on macOS 27: it can report
        // "not registered with launchd" while the agent is alive. If the CLI can
        // list containers, the API server is reachable — which is what matters.
        let result = await run(container, ["ls", "-q"], record: false)
        guard result.status == 0 else { return false }
        let text = result.output.lowercased()
        return !text.contains("xpc connection error") && !text.contains("ensure container system service")
    }

    private func fetchContainerLogs(_ container: String, lines: Int) async -> String {
        let result = await run(container, ["logs", "-n", "\(lines)", containerName], record: false)
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "（容器没有输出日志）" : tailLines(text, count: lines)
    }

    // MARK: - Login helpers

    private func inspectLoginLine(_ line: String) {
        let lower = line.lowercased()
        let prompts = [
            "response type", "2fa", "two-factor", "two factor",
            "verification code", "验证码"
        ]
        if prompts.contains(where: { lower.contains($0) }) {
            if session != .awaitingTwoFactor {
                session = .awaitingTwoFactor
                append("Apple 需要双重认证验证码")
            }
        }
        let failures = [
            "login failed", "failed to login", "authentication failed",
            "incorrect password", "invalid password", "unauthorized",
            "not logged in", "session expired"
        ]
        if failures.contains(where: { lower.contains($0) }) {
            loginError = line
        }
    }

    private func writeLoginEnvironment(email: String, password: String) -> URL {
        try? fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        let url = runtimeDirectory.appendingPathComponent("login.env")
        let contents = "AM_EMAIL=\(email)\nAM_PASS=\(password)\n"
        try? contents.write(to: url, atomically: true, encoding: .utf8)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private func writeLoginScript() -> URL {
        try? fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        let url = containerData.appendingPathComponent("login.sh")
        let script = """
        #!/bin/bash
        cd /app || exit 1
        exec ./wrapper -L "$AM_EMAIL:$AM_PASS" -F
        """
        try? script.write(to: url, atomically: true, encoding: .utf8)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func clearTwoFactorFile() {
        guard let code = twoFactorCode else { return }
        if let existing = try? String(contentsOf: twoFactorFile, encoding: .utf8),
           existing.trimmingCharacters(in: .whitespacesAndNewlines) == code {
            try? fileManager.removeItem(at: twoFactorFile)
        }
        twoFactorCode = nil
    }

    // MARK: - Process plumbing

    private struct ProcessResult {
        var status: Int32 = -1
        var output = ""
        var timedOut = false
        var launchError = false
    }

    @discardableResult
    private func run(
        _ executable: String,
        _ arguments: [String],
        cwd: URL? = nil,
        timeout: TimeInterval? = nil,
        record: Bool = true,
        onLine: ((String) -> Void)? = nil,
        storeAsLoginProcess: Bool = false
    ) async -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let buffer = ProcessOutputBuffer()
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = buffer.consume(data).0
            guard !lines.isEmpty else { return }
            Task { @MainActor in
                for line in lines {
                    onLine?(line)
                    if record { self.append(line) }
                }
            }
        }

        if storeAsLoginProcess { signingInProcess = process }
        currentProcess = process
        let timeoutFlag = TimeoutFlag()

        var timeoutTask: Task<Void, Never>?
        if let timeout {
            timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled, process.isRunning else { return }
                timeoutFlag.trip()
                let pid = process.processIdentifier
                process.terminate()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }

        let once = OnceFlag()
        let result: ProcessResult = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                handle.readabilityHandler = nil
                let rest = handle.availableData
                let tail = buffer.consume(rest).0 + buffer.flush()
                Task { @MainActor in
                    for line in tail {
                        onLine?(line)
                        if record { self.append(line) }
                    }
                }
                guard once.claim() else { return }
                var result = ProcessResult()
                result.status = finished.terminationStatus
                result.output = buffer.text
                result.timedOut = timeoutFlag.isTripped
                continuation.resume(returning: result)
            }
            do {
                try process.run()
            } catch {
                handle.readabilityHandler = nil
                guard once.claim() else { return }
                var result = ProcessResult()
                result.launchError = true
                result.output = "无法启动 \(executable)：\(error.localizedDescription)"
                continuation.resume(returning: result)
            }
        }

        timeoutTask?.cancel()
        if process.isRunning { process.terminate() }
        if self.currentProcess === process { self.currentProcess = nil }
        if self.signingInProcess === process { self.signingInProcess = nil }
        return result
    }

    private func tailLines(_ text: String, count: Int) -> String {
        let lines = text
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(count)
        return lines.joined(separator: "\n")
    }

    // MARK: - Logging / steps

    private func append(_ raw: String) {
        var line = raw.replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        for secret in redactions where !secret.isEmpty {
            line = line.replacingOccurrences(of: secret, with: "••••••")
        }
        line = line.replacingOccurrences(of:home.path,with:"~")
            .replacingOccurrences(of:#"(?i)(authorization|cookie|token|password|am_pass)\s*[:=].*"#,
                                  with:"[已隐藏]",options:.regularExpression)
        if log.last == line { return }
        log.append(String(line.prefix(600)))
        if log.count > 500 { log.removeFirst(log.count - 500) }
        if Self.writesDebugLog {
            let url = runtimeDirectory.appendingPathComponent("am-runtime.log")
            try? fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            let data = Data((line + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// `--am-prepare` is the GUI-session diagnostic; mirror the log to disk so a
    /// stuck container command is visible even before `prepare()` returns.
    public static var diagnosticLogging = false

    private static var writesDebugLog: Bool {
        diagnosticLogging
            || ProcessInfo.processInfo.arguments.contains("--am-prepare")
            || ProcessInfo.processInfo.environment["JACKET_AM_LOG"] == "1"
    }

    private func setStep(_ id: String?, state: AMRuntimeStep.State?, detail: String? = nil) {
        guard let id, let state else { return }
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].state = state
        if let detail { steps[index].detail = detail }
    }

    private func fail(_ message: String) {
        lastError = message
        stage = .failed
        isReady = false
        append(message)
    }

    private func rebuildStepsFromStatus() {
        guard !isPreparing else { return }
        var next = Self.makeSteps()
        func apply(_ id: String, _ done: Bool, _ detail: String) {
            guard let index = next.firstIndex(where: { $0.id == id }) else { return }
            next[index].state = done ? .done : .pending
            next[index].detail = detail
        }
        apply("dependencies", missingRequiredDependencies.isEmpty,
              missingRequiredDependencies.isEmpty ? "已就绪" : "缺少 \(missingRequiredDependencies.map(\.title).joined(separator: "、"))")
        apply("tool", isToolInstalled, isToolInstalled ? toolDirectory.path : "尚未获取")
        apply("service", serviceRunning, serviceRunning ? "运行中" : "未启动")
        apply("container", containerRunning, containerRunning ? "\(containerName) · 已运行" : (containerExists ? "已创建，未运行" : "尚未创建"))
        apply("login", credentialsPresent, credentialsPresent ? accountLabel : "尚未登录")
        steps = next
    }

    private static func makeSteps() -> [AMRuntimeStep] {
        [
            .init(id: "dependencies", title: "检查依赖", detail: "等待检查", state: .pending),
            .init(id: "tool", title: "下载工具", detail: "等待检查", state: .pending),
            .init(id: "service", title: "容器服务", detail: "等待启动", state: .pending),
            .init(id: "container", title: "wrapper 容器", detail: "等待创建", state: .pending),
            .init(id: "login", title: "Apple ID", detail: "等待登录", state: .pending)
        ]
    }

    // MARK: - Filesystem helpers

    private func refreshDependencies() {
        dependencies = [
            AMRuntimeDependency(
                id: "container", title: "Apple Container", command: "container",
                role: .required, hint: "运行 wrapper 虚拟环境", path: locate("container")
            ),
            AMRuntimeDependency(
                id: "go", title: "Go", command: "go",
                role: .required, hint: "编译并运行下载器", path: locate("go")
            ),
            AMRuntimeDependency(
                id: "gpac", title: "GPAC", command: "gpac",
                role: .required, hint: "写入 ALAC 标签与封面", path: locate("gpac")
            ),
            AMRuntimeDependency(
                id: "git", title: "Git", command: "git",
                role: .optional, hint: "首次获取下载器源码", path: locate("git")
            ),
            AMRuntimeDependency(
                id: "ffmpeg", title: "FFmpeg", command: "ffmpeg",
                role: .optional, hint: "可选 · 下载后转码", path: locate("ffmpeg")
            )
        ]
    }

    private func locate(_ command: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(command)",
            "/usr/local/bin/\(command)",
            "/usr/bin/\(command)",
            "/bin/\(command)",
            "/usr/sbin/\(command)"
        ]
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    private func ensureConfigDefaults() {
        let url = toolDirectory.appendingPathComponent("config.yaml")
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if text.isEmpty { text = Self.configTemplate }

        func has(_ key: String) -> Bool {
            text.split(separator: "\n").contains { $0.hasPrefix("\(key):") }
        }
        var additions: [String] = []
        let required: [(String, String)] = [
            ("alac-save-folder", "AM-DL downloads"),
            ("atmos-save-folder", "AM-DL-Atmos downloads"),
            ("aac-save-folder", "AM-DL-AAC downloads"),
            ("decrypt-m3u8-port", "\"127.0.0.1:10020\""),
            ("get-m3u8-port", "\"127.0.0.1:20020\""),
            ("get-m3u8-from-device", "true"),
            ("get-m3u8-mode", "hires"),
            ("alac-max", "192000")
        ]
        for (key, value) in required where !has(key) {
            additions.append("\(key): \(value)")
        }
        guard !additions.isEmpty else { return }
        if !text.hasSuffix("\n") { text += "\n" }
        text += "\n# Added by Jacket\n" + additions.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
        append("已补齐 config.yaml 的必要字段")
    }

    private static let configTemplate = """
    media-user-token: ""
    language: ""
    lrc-type: "lyrics"
    lrc-format: "lrc"
    embed-lrc: true
    save-lrc-file: false
    embed-cover: true
    cover-size: 5000x5000
    cover-format: original
    alac-save-folder: AM-DL downloads
    atmos-save-folder: AM-DL-Atmos downloads
    aac-save-folder: AM-DL-AAC downloads
    max-memory-limit: 1024
    decrypt-m3u8-port: "127.0.0.1:10020"
    get-m3u8-port: "127.0.0.1:20020"
    get-m3u8-from-device: true
    get-m3u8-mode: hires
    aac-type: aac-lc
    alac-max: 192000
    atmos-max: 2768
    storefront: "cn"
    convert-after-download: false
    convert-format: "wav"
    song-file-format: "{SongNumer}. {SongName}"
    album-folder-format: "{AlbumName}"
    artist-folder-format: "{UrlArtistName}"
    playlist-folder-format: "{PlaylistName}"
    explicit-choice: "[E]"
    clean-choice: "[C]"
    apple-master-choice: "[M]"
    """

    // MARK: - Network probe

    /// Non-blocking TCP connect used to decide whether the wrapper is serving.
    private func portOpen(_ port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let flags = fcntl(descriptor, F_GETFL, 0)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var descriptorSet = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&descriptorSet, 1, 400)
        guard ready > 0 else { return false }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0
    }
}

// MARK: - Small utilities

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { return false }
        used = true
        return true
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var tripped = false

    func trip() {
        lock.lock()
        tripped = true
        lock.unlock()
    }

    var isTripped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tripped
    }
}

private final class ProcessOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = Data()
    private var collected = Data()

    /// Returns complete lines plus the accumulated output.
    func consume(_ data: Data) -> ([String], String) {
        lock.lock()
        defer { lock.unlock() }
        guard !data.isEmpty else {
            return ([], String(data: collected, encoding: .utf8) ?? "")
        }
        collected.append(data)
        partial.append(data)
        var lines: [String] = []
        while let index = partial.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = partial[partial.startIndex..<index]
            partial.removeSubrange(partial.startIndex...index)
            if let text = String(data: lineData, encoding: .utf8) {
                lines.append(text)
            }
        }
        if collected.count > 2_000_000 {
            collected.removeFirst(collected.count - 2_000_000)
        }
        return (lines, String(data: collected, encoding: .utf8) ?? "")
    }

    func flush() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard !partial.isEmpty else { return [] }
        let text = String(data: partial, encoding: .utf8) ?? ""
        partial.removeAll()
        return text.isEmpty ? [] : [text]
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: collected, encoding: .utf8) ?? ""
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = JacketAppVariant.credentialService

    static func save(password: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(password.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func password(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
