import Foundation

/// A private go2rtc for the app, so the camera can be watched while the agent is stopped.
///
/// It listens on its own loopback ports, so it never collides with the agent's
/// go2rtc. A keep-alive consumer holds the Nest session open, which keeps the
/// picture at full resolution and makes each snapshot fast.
public actor CameraPreview {
    public static let ports = Go2RTC.Ports.preview

    private let paths: AppPaths
    private let log: LogFile
    private var go2rtc: ChildProcess?
    private var keepAlive: ChildProcess?
    private var nest: NestreamConfig.Nest?

    public init(paths: AppPaths, log: LogFile) {
        self.paths = paths
        self.log = log
    }

    /// Starts the preview, or restarts it when the Nest settings changed or a process exited.
    public func ensureRunning(nest: NestreamConfig.Nest, go2rtcURL: URL, ffmpegURL: URL) async throws {
        if go2rtc?.isRunning == true, self.nest == nest {
            if keepAlive?.isRunning != true {
                try startKeepAlive(ffmpegURL: ffmpegURL)
            }
            return
        }
        await stop()
        Self.killLeftovers(paths: paths)
        try paths.createDirectories()
        try Data(Go2RTC.configText(ffmpegPath: ffmpegURL.path, ports: Self.ports).utf8)
            .write(to: paths.previewGo2RTCConfigFile, options: .atomic)
        go2rtc = try ChildProcess(
            name: "go2rtc",
            executable: go2rtcURL,
            arguments: ["-config", paths.previewGo2RTCConfigFile.path],
            environment: Go2RTC.environment(for: nest),
            log: log
        )
        self.nest = nest
        recordPIDs()
        for _ in 0..<20 {
            if await Go2RTC.responds(Self.ports) { break }
            guard go2rtc?.isRunning == true else {
                throw NestreamError("プレビュー用の go2rtc が起動直後に終了しました。")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        try startKeepAlive(ffmpegURL: ffmpegURL)
    }

    public func stop() async {
        await keepAlive?.stop(timeout: .seconds(3))
        await go2rtc?.stop(timeout: .seconds(3))
        keepAlive = nil
        go2rtc = nil
        nest = nil
        try? FileManager.default.removeItem(at: paths.previewPIDFile)
    }

    private func startKeepAlive(ffmpegURL: URL) throws {
        keepAlive = try ChildProcess(
            name: "keepalive",
            executable: ffmpegURL,
            arguments: FFmpegCommand.keepAliveArguments(input: Self.ports.rtspURL),
            log: log
        )
        recordPIDs()
    }

    private func recordPIDs() {
        PIDFile.record([go2rtc, keepAlive], at: paths.previewPIDFile)
    }

    /// Stops preview processes left by an earlier run of the app. Safe to call when quitting.
    public nonisolated static func killLeftovers(paths: AppPaths) {
        PIDFile.killLeftovers(at: paths.previewPIDFile)
    }
}
