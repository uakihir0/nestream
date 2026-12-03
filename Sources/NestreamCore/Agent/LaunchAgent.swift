import Foundation

/// Registers the agent with launchd so it keeps running without the app,
/// restarts after crashes and starts again at login.
public struct LaunchAgent: Sendable {
    public static let label = "local.nestream.agent"
    /// 終了時に YouTube の配信枠を complete まで遷移させるための猶予。
    static let exitTimeout: TimeInterval = 60

    public enum State: Equatable, Sendable {
        /// Not registered; streaming is stopped.
        case notInstalled
        /// Registered but the process is not running (e.g. waiting for a throttled restart).
        case waiting(lastExitCode: Int32?)
        case running(pid: Int32)
    }

    public let paths: AppPaths

    public init(paths: AppPaths = .standard) {
        self.paths = paths
    }

    public var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    private var domain: String { "gui/\(getuid())" }
    private var service: String { "\(domain)/\(Self.label)" }

    public func propertyList() -> [String: Any] {
        var environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        if let home = ProcessInfo.processInfo.environment["NESTREAM_HOME"] {
            environment["NESTREAM_HOME"] = home
        }
        return [
            "Label": Self.label,
            "ProgramArguments": [paths.agentExecutable.path, "run"],
            "EnvironmentVariables": environment,
            "RunAtLoad": true,
            "KeepAlive": true,
            // 起動直後に落ち続ける場合でも launchd が詰めて再起動しないようにする。
            "ThrottleInterval": 10,
            "ExitTimeOut": Int(Self.exitTimeout),
            "ProcessType": "Interactive",
            "StandardOutPath": paths.launchdLog.path,
            "StandardErrorPath": paths.launchdLog.path,
        ]
    }

    /// Writes the plist and (re)loads the job, which starts the agent immediately.
    public func install() throws {
        try paths.createDirectories()
        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList(), format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
        try unload()
        try launchctl(["bootstrap", domain, plistURL.path]).check("エージェントを登録できませんでした")
    }

    /// Stops the agent and keeps it from starting at login.
    /// Blocks until the agent has finished closing the current broadcast.
    public func uninstall() throws {
        try unload()
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// `launchctl bootout` returns before the job exits, so wait for the
    /// process ourselves (launchd sends SIGKILL after `ExitTimeOut`).
    private func unload() throws {
        guard let result = try? launchctl(["print", service]), result.status == 0 else { return }
        let pid: Int32? = if case .running(let pid) = Self.parse(printOutput: result.output) { pid } else { nil }
        try launchctl(["bootout", service]).check("エージェントを停止できませんでした")
        let deadline = Date().addingTimeInterval(Self.exitTimeout + 10)
        while Date() < deadline {
            let exited = pid.map { kill($0, 0) != 0 && errno == ESRCH } ?? true
            if exited, !isLoaded { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw NestreamError("エージェントが終了しませんでした")
    }

    public var isLoaded: Bool {
        (try? launchctl(["print", service]).status) == 0
    }

    public func state() -> State {
        guard let result = try? launchctl(["print", service]), result.status == 0 else {
            return .notInstalled
        }
        return Self.parse(printOutput: result.output)
    }

    static func parse(printOutput output: String) -> State {
        func value(_ key: String) -> String? {
            output.split(whereSeparator: \.isNewline)
                .lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("\(key) = ") }
                .map { String($0.dropFirst(key.count + 3)) }
        }
        if value("state") == "running", let pid = value("pid").flatMap(Int32.init) {
            return .running(pid: pid)
        }
        return .waiting(lastExitCode: value("last exit code").flatMap { Int32($0.prefix { $0 != " " }) })
    }

    // MARK: - launchctl

    struct Result {
        let status: Int32
        let output: String

        @discardableResult
        func check(_ message: String) throws -> Result {
            guard status == 0 else {
                throw NestreamError("\(message) (launchctl \(status)): \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            return self
        }
    }

    @discardableResult
    func launchctl(_ arguments: [String]) throws -> Result {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}

/// Copies the agent and go2rtc from the app bundle (or build directory) to a
/// stable location under Application Support that launchd can always reach.
public enum AgentInstaller {
    public struct Sources: Sendable {
        public var agent: URL
        public var go2rtc: URL?

        public init(agent: URL, go2rtc: URL?) {
            self.agent = agent
            self.go2rtc = go2rtc
        }
    }

    /// Returns `true` when any file changed (the running agent needs a restart to use it).
    @discardableResult
    public static func install(from sources: Sources, paths: AppPaths) throws -> Bool {
        try paths.createDirectories()
        var changed = try copyIfNeeded(sources.agent, to: paths.agentExecutable)
        if let go2rtc = sources.go2rtc {
            changed = try copyIfNeeded(go2rtc, to: paths.installedGo2RTC) || changed
        }
        return changed
    }

    private static func copyIfNeeded(_ source: URL, to destination: URL) throws -> Bool {
        let fileManager = FileManager.default
        let source = source.resolvingSymlinksInPath()
        guard source.standardizedFileURL != destination.standardizedFileURL else { return false }
        if fileManager.contentsEqual(atPath: source.path, andPath: destination.path) {
            return false
        }
        // 実行中のバイナリを上書きするとコード署名の検証で強制終了されるため、
        // 一時ファイルへコピーしてから rename で差し替える。
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)")
        try fileManager.copyItem(at: source, to: temporary)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
        removexattr(temporary.path, "com.apple.quarantine", 0)
        if rename(temporary.path, destination.path) != 0 {
            let code = errno
            try? fileManager.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "\(destination.lastPathComponent) を配置できません: \(String(cString: strerror(code)))",
            ])
        }
        return true
    }
}
