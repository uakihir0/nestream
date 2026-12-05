import Foundation

/// File locations shared by the app and the agent.
///
/// Everything lives under `~/Library/Application Support/Nestream` so that the
/// agent keeps working even if the app bundle is moved or replaced.
/// `NESTREAM_HOME` overrides the root, which is handy for development and tests.
public struct AppPaths: Sendable, Equatable {
    public let root: URL
    public let logsDirectory: URL

    public init(root: URL, logsDirectory: URL? = nil) {
        self.root = root
        self.logsDirectory = logsDirectory ?? root.appendingPathComponent("Logs", isDirectory: true)
    }

    public static var standard: AppPaths {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["NESTREAM_HOME"], !override.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let library = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
        return AppPaths(
            root: library.appendingPathComponent("Application Support/Nestream", isDirectory: true),
            logsDirectory: library.appendingPathComponent("Logs/Nestream", isDirectory: true)
        )
    }

    /// 設定 (秘密情報を含むため 0600 で保存する)。
    public var configFile: URL { root.appendingPathComponent("config.json") }
    /// エージェントが保持する YouTube の再利用ストリームと配信枠。
    public var stateFile: URL { root.appendingPathComponent("state.json") }
    /// エージェントの現在の状態。アプリが読み取って表示する。
    public var statusFile: URL { root.appendingPathComponent("status.json") }
    /// go2rtc の設定。秘密情報は含まず、環境変数のプレースホルダーだけを書く。
    public var go2rtcConfigFile: URL { root.appendingPathComponent("go2rtc.yaml") }
    /// launchd から起動される実行ファイルの置き場所。
    public var binDirectory: URL { root.appendingPathComponent("bin", isDirectory: true) }
    public var agentExecutable: URL { binDirectory.appendingPathComponent("nestream-agent") }
    public var installedGo2RTC: URL { binDirectory.appendingPathComponent("go2rtc") }
    public var agentLog: URL { logsDirectory.appendingPathComponent("agent.log") }
    /// launchd が標準出力・標準エラーを書き出す先。クラッシュ時の調査用。
    public var launchdLog: URL { logsDirectory.appendingPathComponent("launchd.log") }
    /// 前回起動した子プロセスの PID。異常終了後の残留プロセス掃除に使う。
    public var childPIDFile: URL { root.appendingPathComponent("children.pid") }
    /// アプリがカメラを表示するための go2rtc (エージェント停止中だけ動く)。
    public var previewGo2RTCConfigFile: URL { root.appendingPathComponent("preview-go2rtc.yaml") }
    public var previewPIDFile: URL { root.appendingPathComponent("preview.pid") }
    public var previewLog: URL { logsDirectory.appendingPathComponent("preview.log") }
    /// 1 秒・5 秒ごとのプレビューで FFmpeg が書き出す最新のカメラ映像。
    public var previewFrameFile: URL { root.appendingPathComponent("preview-frame.jpg") }
    public var previewFramePIDFile: URL { root.appendingPathComponent("preview-frame.pid") }

    public func createDirectories() throws {
        let fileManager = FileManager.default
        for directory in [root, binDirectory, logsDirectory] {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }
}

extension FileManager {
    /// Writes `data` atomically and restricts it to the current user.
    public func writePrivateFile(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
