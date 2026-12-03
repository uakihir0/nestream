import AppKit
import Foundation
import NestreamCore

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
    /// 直近のカメラ映像。配信中だけ go2rtc から取得する。
    @Published private(set) var snapshot: NSImage?
    @Published private(set) var snapshotDate: Date?
    /// 直近 15 分のエラー行数（サイドバーのログに表示）。
    @Published private(set) var recentErrorCount: Int?
    private var lastErrorScan = Date.distantPast
    @Published var showsLegacyNotice = false

    let paths = AppPaths.standard
    private let launchAgent: LaunchAgent
    private var started = false
    private var refreshTask: Task<Void, Never>?
    private var authorizationTask: Task<Void, Never>?

    init() {
        launchAgent = LaunchAgent(paths: paths)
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
        showsLegacyNotice = FileManager.default.fileExists(atPath: paths.legacyEnvironmentFile.path)
            && !UserDefaults.standard.bool(forKey: "legacyNoticeDismissed")
        installAgentBinaries()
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

    private nonisolated static func countRecentErrors(in url: URL) -> Int {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let cutoff = formatter.string(from: Date().addingTimeInterval(-15 * 60))
        return LogReader.tail(of: url, maxLines: 300)
            .filter { $0.contains(" ERROR ") && String($0.prefix(19)) >= cutoff }
            .count
    }

    /// Fetches a still frame from go2rtc while the agent is running.
    func refreshSnapshot() async {
        guard case .running = agentState else {
            snapshot = nil
            snapshotDate = nil
            return
        }
        var request = URLRequest(url: Go2RTC.snapshotURL, timeoutInterval: 8)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = NSImage(data: data)
        else { return }
        snapshot = image
        snapshotDate = Date()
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
                    Task { @MainActor in NSWorkspace.shared.open(url) }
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

    func cancelAuthorization() {
        authorizationTask?.cancel()
    }

    func dismissLegacyNotice() {
        UserDefaults.standard.set(true, forKey: "legacyNoticeDismissed")
        showsLegacyNotice = false
    }

    // MARK: - Shortcuts

    func open(_ url: URL?) {
        if let url { NSWorkspace.shared.open(url) }
    }

    func openCameraPreview() {
        NSWorkspace.shared.open(Go2RTC.webURL)
    }

    func revealLogs() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.agentLog])
    }

    func revealDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.configFile])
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
