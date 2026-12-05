import AppKit
import Foundation
import NestreamCore
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var selection: SidebarPage? = .dashboard
    @Published var config = NestreamConfig()
    @Published private(set) var savedConfig = NestreamConfig()
    @Published private(set) var agentState: LaunchAgent.State = .notInstalled
    @Published private(set) var status: AgentStatus?
    @Published private(set) var ffmpegURL: URL?
    @Published private(set) var go2rtcAvailable = true
    @Published private(set) var busyMessage: String?
    @Published private(set) var isAuthorizing = false
    /// 配信中に設定を保存した。反映には再起動が必要。
    @Published private(set) var needsRestart = false
    @Published var alertMessage: String?
    /// 直近のカメラ映像。配信中はエージェントの go2rtc、停止中はプレビュー用の go2rtc から取得する。
    @Published private(set) var snapshot: NSImage?
    @Published private(set) var snapshotDate: Date?
    /// 配信していない間、アプリ専用の go2rtc でカメラを表示している。
    @Published private(set) var isPreviewing = false
    /// カメラ映像を取得している go2rtc。映像を表示できないときは nil。
    @Published private(set) var cameraPorts: Go2RTC.Ports?
    /// リアルタイム表示で映像が再生されている。
    @Published private(set) var isLivePlaying = false
    /// 最高画質に上がった go2rtc。表示はここに接続してから始める
    /// （低解像度のうちに始めると、リアルタイム表示は切り替わりでデコードに失敗し、
    /// 静止画は FFmpeg が最初の 640x360 のまま書き出し続けるため）。
    @Published private(set) var warmPorts: Go2RTC.Ports?
    private var warmSize = FrameSize(width: 1920, height: 1080)
    private var warmUp: (ports: Go2RTC.Ports, first: FrameSize?, since: Date)?
    /// リンクや Google の認証を開くブラウザ（バンドル ID）。空ならシステムの既定。
    @Published var browserBundleID = UserDefaults.standard.string(forKey: BrowserChoice.defaultsKey) ?? "" {
        didSet { UserDefaults.standard.set(browserBundleID, forKey: BrowserChoice.defaultsKey) }
    }
    @Published var previewMode = PreviewMode.saved {
        didSet { UserDefaults.standard.set(previewMode.rawValue, forKey: PreviewMode.defaultsKey) }
    }
    @Published private(set) var previewError: String?
    private var previewStartedAt: Date?
    /// 直近 15 分のエラー行数（サイドバーのログに表示）。
    @Published private(set) var recentErrorCount: Int?
    private var lastErrorScan = Date.distantPast

    let paths = AppPaths.standard
    private let launchAgent: LaunchAgent
    private let preview: CameraPreview
    private let frameGrabber: FrameGrabber
    private let previewLog: LogFile
    private var started = false
    private var refreshTask: Task<Void, Never>?
    private var authorizationTask: Task<Void, Never>?

    init() {
        launchAgent = LaunchAgent(paths: paths)
        previewLog = LogFile(url: paths.previewLog, maxBytes: 1024 * 1024, keep: 1, echo: false)
        preview = CameraPreview(paths: paths, log: previewLog)
        frameGrabber = FrameGrabber(paths: paths, log: previewLog)
    }

    // MARK: - Derived state

    var hasUnsavedChanges: Bool { config != savedConfig }

    /// Settings page that still needs input, used when jumping to settings.
    var firstIncompleteSettingsPage: SidebarPage {
        if !config.isNestConfigured { return .nest }
        if !config.isYouTubeAuthorized { return .youtube }
        return config.problems().isEmpty ? .nest : .broadcast
    }

    func hasUnsavedChanges(on page: SidebarPage) -> Bool {
        switch page {
        case .nest: config.nest != savedConfig.nest
        case .youtube:
            config.youtube.clientID != savedConfig.youtube.clientID
                || config.youtube.clientSecret != savedConfig.youtube.clientSecret
                || config.youtube.refreshToken != savedConfig.youtube.refreshToken
        case .broadcast:
            config.video != savedConfig.video
                || config.youtube.privacy != savedConfig.youtube.privacy
                || config.youtube.titleTemplate != savedConfig.youtube.titleTemplate
                || config.youtube.description != savedConfig.youtube.description
                || config.youtube.audioLanguage != savedConfig.youtube.audioLanguage
                || config.notifications != savedConfig.notifications
        case .advanced: config.advanced != savedConfig.advanced
        case .dashboard, .logs: false
        }
    }

    /// Whether the page still has something the user must fill in.
    func needsAttention(_ page: SidebarPage) -> Bool {
        switch page {
        case .nest: !savedConfig.isNestConfigured
        case .youtube: !savedConfig.isYouTubeAuthorized
        case .broadcast:
            !Bitrate.isValid(savedConfig.video.audioBitrate)
                || (savedConfig.video.mode == .transcode && !Bitrate.isValid(savedConfig.video.videoBitrate))
                || TitleTemplate.validate(savedConfig.youtube.titleTemplate) != nil
                || savedConfig.notifications.discordWebhookProblem != nil
        case .advanced: savedConfig.timeZoneValue == nil || ffmpegURL == nil
        case .dashboard, .logs: false
        }
    }
    var isEnabled: Bool { agentState != .notInstalled }
    var isBusy: Bool { busyMessage != nil }
    var overall: OverallState { OverallState(agent: agentState, status: status) }

    var currentSlot: ArchiveSlot {
        if let start = status?.slotStart, let end = status?.slotEnd, end > Date(), overall.isActive {
            return ArchiveSlot(start: start, end: end, key: "")
        }
        return RotationSchedule(timeZone: savedConfig.timeZoneValue ?? .current).slot(containing: Date())
    }

    // MARK: - Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        do {
            try paths.createDirectories()
            config = try ConfigStore.load(paths: paths)
            savedConfig = config
        } catch {
            alertMessage = "設定を読み込めませんでした: \(error.localizedDescription)"
        }
        installAgentBinaries()
        Self.killCameraProcesses(paths: paths)
        let paths = self.paths
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            Self.killCameraProcesses(paths: paths)
        }
        await refresh()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        let launchAgent = self.launchAgent
        agentState = await Task.detached { launchAgent.state() }.value
        status = AgentStatusFile(url: paths.statusFile).read()
        ffmpegURL = Executables.ffmpeg(configuredPath: savedConfig.advanced.ffmpegPath)
        go2rtcAvailable = Executables.go2rtc(paths: paths) != nil
        if Date().timeIntervalSince(lastErrorScan) > 15 {
            lastErrorScan = Date()
            let url = paths.agentLog
            recentErrorCount = await Task.detached { Self.countRecentErrors(in: url) }.value
        }
    }

    private nonisolated static func killCameraProcesses(paths: AppPaths) {
        FrameGrabber.killLeftovers(paths: paths)
        CameraPreview.killLeftovers(paths: paths)
    }

    private nonisolated static func countRecentErrors(in url: URL) -> Int {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let cutoff = formatter.string(from: Date().addingTimeInterval(-15 * 60))
        return LogReader.tail(of: url, maxLines: 300)
            .filter { $0.contains(" ERROR ") && String($0.prefix(19)) >= cutoff }
            .count
    }

    /// Whether there is a camera feed to show (the agent's, or the app's own preview).
    var isCameraAvailable: Bool {
        if case .running = agentState { return true }
        return agentState == .notInstalled && canPreview
    }

    /// Whether the camera can be shown without the agent.
    var canPreview: Bool {
        savedConfig.isNestConfigured && ffmpegURL != nil && Executables.go2rtc(paths: paths) != nil
    }

    /// Picks the go2rtc to watch (the agent's while it runs, otherwise the app's own)
    /// and keeps the still-frame writer in step with the preview mode.
    /// Called about once a second while the dashboard is visible.
    func updateCamera() async {
        guard previewMode != .hidden else {
            await stopCamera()
            snapshot = nil
            snapshotDate = nil
            previewError = nil
            return
        }
        let ports: Go2RTC.Ports?
        switch agentState {
        case .running:
            await stopPreview()
            ports = .agent
        case .notInstalled where canPreview:
            ports = await startPreview() ? CameraPreview.ports : nil
        default:
            await stopPreview()
            ports = nil
        }
        if cameraPorts != ports {
            cameraPorts = ports
            isLivePlaying = false
            warmPorts = nil
            warmUp = nil
        }
        if let ports, warmPorts != ports {
            await checkWarmUp(ports)
        }

        guard let ports, warmPorts == ports, let interval = previewMode.interval, let ffmpegURL else {
            await frameGrabber.stop()
            if ports == nil || previewMode == .live {
                snapshot = nil
                snapshotDate = nil
            }
            checkPreviewProgress(hasPicture: isLivePlaying)
            return
        }
        do {
            try await frameGrabber.ensureRunning(input: ports.rtspURL, interval: interval, size: warmSize, ffmpegURL: ffmpegURL)
        } catch {
            previewError = error.localizedDescription
            return
        }
        loadFrame()
        checkPreviewProgress(hasPicture: snapshot != nil)
    }

    private func checkWarmUp(_ ports: Go2RTC.Ports) async {
        var state = warmUp?.ports == ports ? warmUp! : (ports: ports, first: nil, since: Date())
        if let size = await Go2RTC.frameSize(ports) {
            if CameraWarmUp.isReady(first: state.first, current: size, best: nil)
                || Date().timeIntervalSince(state.since) > CameraWarmUp.timeout {
                warmPorts = ports
                warmSize = size
                warmUp = nil
                return
            }
            state.first = state.first ?? size
        }
        warmUp = state
    }

    /// Loads the JPEG written by the frame grabber when it is newer than the one shown.
    private func loadFrame() {
        let url = frameGrabber.frameURL
        guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              modified != snapshotDate,
              let image = NSImage(contentsOf: url)
        else { return }
        snapshot = image
        snapshotDate = modified
    }

    private func checkPreviewProgress(hasPicture: Bool) {
        if hasPicture {
            previewError = nil
        } else if isPreviewing, let since = previewStartedAt, Date().timeIntervalSince(since) > 30 {
            previewError = "カメラの映像を取得できません。Nest の認証情報を確認してください。"
        }
    }

    func setLivePlaying(_ playing: Bool) {
        isLivePlaying = playing
    }

    func logLiveView(_ message: String) {
        previewLog.log(.warning, message, source: "live")
    }

    private func startPreview() async -> Bool {
        guard let go2rtcURL = Executables.go2rtc(paths: paths), let ffmpegURL else { return false }
        do {
            try await preview.ensureRunning(nest: savedConfig.nest, go2rtcURL: go2rtcURL, ffmpegURL: ffmpegURL)
            if !isPreviewing {
                isPreviewing = true
                previewStartedAt = Date()
                previewError = nil
            }
            return true
        } catch {
            previewError = error.localizedDescription
            return false
        }
    }

    private func stopPreview() async {
        guard isPreviewing else { return }
        await frameGrabber.stop()
        await preview.stop()
        isPreviewing = false
        previewStartedAt = nil
        previewError = nil
    }

    /// Stops everything the dashboard started for showing the camera.
    func stopCamera() async {
        await frameGrabber.stop()
        await stopPreview()
        cameraPorts = nil
        isLivePlaying = false
        warmPorts = nil
        warmUp = nil
    }

    // MARK: - Agent control

    func startStreaming() async {
        if hasUnsavedChanges, !saveConfig() { return }
        let problems = savedConfig.problems()
        guard problems.isEmpty else {
            alertMessage = "設定を完了してください。\n\n" + problems.joined(separator: "\n")
            selection = firstIncompleteSettingsPage
            return
        }
        guard ffmpegURL != nil else {
            alertMessage = "FFmpeg が見つかりません。ターミナルで `brew install ffmpeg` を実行してください。"
            return
        }
        installAgentBinaries()
        // Nest への接続を二重にしないよう、プレビューを止めてからエージェントに渡す。
        await stopPreview()
        await perform("配信を開始しています") { agent in try agent.install() }
    }

    func stopStreaming() async {
        await perform("配信を終了し、アーカイブを確定しています") { agent in try agent.uninstall() }
    }

    func restartStreaming() async {
        installAgentBinaries()
        await perform("設定を反映して再起動しています") { agent in try agent.install() }
    }

    private func perform(_ message: String, _ operation: @escaping @Sendable (LaunchAgent) throws -> Void) async {
        busyMessage = message
        defer { busyMessage = nil }
        let launchAgent = self.launchAgent
        do {
            try await Task.detached { try operation(launchAgent) }.value
            needsRestart = false
        } catch {
            alertMessage = error.localizedDescription
        }
        await refresh()
    }

    /// Copies the agent and go2rtc to Application Support, where launchd runs them from.
    private func installAgentBinaries() {
        guard let sources = BundledBinaries.locate() else {
            alertMessage = "同梱のエージェントが見つかりません。scripts/build-macos-app.sh でアプリを作成してください。"
            return
        }
        do {
            try AgentInstaller.install(from: sources, paths: paths)
        } catch {
            alertMessage = "エージェントを配置できませんでした: \(error.localizedDescription)"
        }
    }

    // MARK: - Settings

    @discardableResult
    func saveConfig() -> Bool {
        do {
            try ConfigStore.save(config, paths: paths)
            if isEnabled, config != savedConfig {
                needsRestart = true
            }
            savedConfig = config
            ffmpegURL = Executables.ffmpeg(configuredPath: savedConfig.advanced.ffmpegPath)
            return true
        } catch {
            alertMessage = "設定を保存できませんでした: \(error.localizedDescription)"
            return false
        }
    }

    func revertConfig() {
        config = savedConfig
    }

    func authorizeYouTube() {
        guard config.hasYouTubeClient else {
            alertMessage = "YouTube の Client ID と Client Secret を先に入力してください。"
            return
        }
        let authorizer = YouTubeAuthorizer(clientID: config.youtube.clientID, clientSecret: config.youtube.clientSecret)
        isAuthorizing = true
        authorizationTask = Task {
            defer { isAuthorizing = false }
            do {
                let token = try await authorizer.authorize { url in
                    Task { @MainActor in self.openInBrowser(url) }
                }
                config.youtube.refreshToken = token
                saveConfig()
                NSApp.activate()
            } catch is CancellationError {
                // ユーザーが取り消した。
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    @Published private(set) var isSendingTestNotification = false

    /// Posts a test message with the Webhook URL being edited (saved or not).
    func sendTestNotification() {
        guard let webhook = DiscordWebhook(config.notifications.discordWebhookURL) else {
            alertMessage = DiscordWebhook.validate(config.notifications.discordWebhookURL)
            return
        }
        isSendingTestNotification = true
        Task {
            defer { isSendingTestNotification = false }
            do {
                try await webhook.post(BroadcastNotice.testMessage)
                alertMessage = "Discord にテストメッセージを投稿しました。"
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    func cancelAuthorization() {
        authorizationTask?.cancel()
    }

    // MARK: - Shortcuts

    func openInBrowser(_ url: URL) {
        BrowserChoice.open(url, bundleID: browserBundleID)
    }

    func open(_ url: URL?) {
        if let url { openInBrowser(url) }
    }

    func openCameraPreview() {
        openInBrowser((cameraPorts ?? .agent).webURL)
    }

    func revealLogs() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.agentLog])
    }

    func revealDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.configFile])
    }

    // MARK: - Export / import

    /// Writes the saved settings (including secrets) to a file the user picks.
    func exportSettings() {
        let panel = NSSavePanel()
        panel.title = "設定を書き出す"
        panel.message = hasUnsavedChanges
            ? "保存済みの設定を書き出します（未保存の変更は含まれません）。ファイルには Client Secret と Refresh Token が含まれます。"
            : "ファイルには Client Secret と Refresh Token が含まれます。安全な場所に保管してください。"
        panel.nameFieldStringValue = ConfigTransfer.suggestedFileName()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConfigTransfer.export(savedConfig, to: url)
        } catch {
            alertMessage = "設定を書き出せませんでした: \(error.localizedDescription)"
        }
    }

    /// Replaces all settings with those in a file the user picks, after confirmation.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.title = "設定を読み込む"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let imported: NestreamConfig
        do {
            imported = try ConfigTransfer.importConfig(from: url)
        } catch {
            alertMessage = "設定を読み込めませんでした: \(error.localizedDescription)"
            return
        }
        guard imported != savedConfig || hasUnsavedChanges else {
            alertMessage = "読み込んだ設定は現在の設定と同じです。"
            return
        }

        let alert = NSAlert()
        alert.messageText = "現在の設定を置き換えますか？"
        var details = ["「\(url.lastPathComponent)」の内容で、すべての設定を上書きします。"]
        if hasUnsavedChanges { details.append("未保存の変更は失われます。") }
        if isEnabled { details.append("配信中の場合、反映には再起動が必要です。") }
        if !imported.problems().isEmpty { details.append("読み込んだ設定には未入力または誤りのある項目があります。") }
        alert.informativeText = details.joined(separator: "\n")
        alert.addButton(withTitle: "置き換える")
        alert.addButton(withTitle: "キャンセル")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        config = imported
        if saveConfig(), !imported.problems().isEmpty {
            selection = firstIncompleteSettingsPage
        }
    }
}

/// Locates the agent and go2rtc next to the app executable (bundle or `swift build` output).
enum BundledBinaries {
    static func locate() -> AgentInstaller.Sources? {
        guard let directory = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else {
            return nil
        }
        let agent = directory.appendingPathComponent("nestream-agent")
        guard FileManager.default.isExecutableFile(atPath: agent.path) else { return nil }
        return AgentInstaller.Sources(agent: agent, go2rtc: go2rtc(near: directory))
    }

    private static var hostArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "amd64"
        #endif
    }

    private static func go2rtc(near directory: URL) -> URL? {
        let fileManager = FileManager.default
        let bundled = directory.appendingPathComponent("go2rtc")
        if fileManager.isExecutableFile(atPath: bundled.path) { return bundled }
        if let override = ProcessInfo.processInfo.environment["NESTREAM_GO2RTC"],
           fileManager.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        // 開発時 (swift run) はリポジトリの vendor/go2rtc を使う。
        let vendor = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("vendor/go2rtc")
        let candidates = (try? fileManager.contentsOfDirectory(at: vendor, includingPropertiesForKeys: nil)) ?? []
        return candidates
            .filter { $0.lastPathComponent.hasPrefix("go2rtc-") && $0.lastPathComponent.hasSuffix(hostArchitecture) }
            .filter { fileManager.isExecutableFile(atPath: $0.path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .last
    }
}
