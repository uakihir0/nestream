import Darwin
import Foundation

/// Keeps go2rtc and FFmpeg running and rotates YouTube broadcasts at slot boundaries.
///
/// At each boundary:
///   complete the current broadcast -> stop FFmpeg -> create and bind the next
///   broadcast -> restart FFmpeg -> transition to `live` once ingest is active.
/// Completing through the API (instead of merely dropping RTMP) makes YouTube
/// keep each slot as its own archive.
public actor Supervisor {
    struct SavedBroadcast: Codable, Equatable {
        var id: String
        var slotKey: String
        var slotEnd: Date
    }

    struct State: Codable, Equatable {
        var stream: YouTubeStream?
        var broadcast: SavedBroadcast?
    }

    /// Wait for the next slot instead of starting a broadcast this close to a boundary.
    static let rotationGuard: TimeInterval = 30
    static let maxRetryDelay: TimeInterval = 120

    private let config: NestreamConfig
    private let paths: AppPaths
    private let log: LogFile
    private let youtube: any YouTubeAPI
    private let schedule: RotationSchedule
    private let ffmpegURL: URL
    private let go2rtcURL: URL
    private let stopping = Locked(false)
    private let statusFile: AgentStatusFile

    private var state: State
    private var status: AgentStatus
    private var lastStatusWrite = Date.distantPast
    private var go2rtc: ChildProcess?
    private var ffmpeg: ChildProcess?

    public init(
        config: NestreamConfig,
        paths: AppPaths,
        log: LogFile,
        ffmpegURL: URL,
        go2rtcURL: URL,
        youtube: (any YouTubeAPI)? = nil
    ) {
        self.config = config
        self.paths = paths
        self.log = log
        self.ffmpegURL = ffmpegURL
        self.go2rtcURL = go2rtcURL
        self.youtube = youtube ?? YouTubeClient(
            clientID: config.youtube.clientID.trimmed,
            clientSecret: config.youtube.clientSecret.trimmed,
            refreshToken: config.youtube.refreshToken.trimmed
        )
        self.schedule = RotationSchedule(timeZone: config.timeZoneValue ?? .current)
        self.statusFile = AgentStatusFile(url: paths.statusFile)
        self.state = Self.loadState(from: paths.stateFile)
        self.status = AgentStatus(phase: .starting, message: "エージェントを起動しています")
    }

    /// Safe to call from a signal handler queue.
    public nonisolated func requestStop() {
        stopping.set(true)
    }

    private var isStopping: Bool { stopping.current }

    // MARK: - Main loop

    public func run() async {
        log.info("Agent started (pid \(getpid())); rotation at \(schedule.hoursLabel) \(schedule.timeZone.identifier), video \(config.video.mode.rawValue)")
        updateStatus(.starting, "エージェントを起動しています")
        killStaleChildren()

        let activity = config.advanced.preventSleep
            ? ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                reason: "Streaming Nest Cam to YouTube Live"
            )
            : nil
        defer { activity.map(ProcessInfo.processInfo.endActivity) }

        var failures = 0
        while !isStopping {
            do {
                try await runCycle()
                failures = 0
            } catch {
                failures += 1
                let message = error.localizedDescription
                log.error("Cycle failed: \(message)")
                status.lastError = String(message.prefix(500))
                status.lastErrorAt = Date()
                updateStatus(.retrying, "エラーから復旧しています")
                // 認証エラーなど直らない失敗で API を叩き続けないよう、連続失敗ほど待つ。
                await sleep(Self.retryDelay(base: config.advanced.restartDelay, failures: failures))
            }
        }
        await shutdown()
    }

    static func retryDelay(base: TimeInterval, failures: Int) -> TimeInterval {
        min(base * pow(2, Double(max(failures - 1, 0))), maxRetryDelay)
    }

    private func runCycle() async throws {
        try await ensureGo2RTC()

        let slot = schedule.slot(containing: Date())
        let remaining = slot.end.timeIntervalSinceNow
        if remaining < Self.rotationGuard {
            log.info("Next rotation is in \(Int(remaining))s; waiting for the new slot")
            status.broadcastID = nil
            updateStatus(.rotating, "次のアーカイブ枠を待っています")
            await sleep(max(remaining, 1))
            return
        }

        status.slotStart = slot.start
        status.slotEnd = slot.end
        updateStatus(.preparing, "YouTube の配信枠を準備しています")
        let stream = try await ensureStream()
        let (broadcastID, lifecycle) = try await ensureBroadcast(for: slot, stream: stream)
        status.broadcastID = broadcastID
        try await ensureFFmpeg(stream: stream)

        if lifecycle != "live" {
            updateStatus(.waitingIngest, "YouTube が映像を受信するのを待っています")
            try await waitForIngestAndGoLive(broadcastID: broadcastID, stream: stream)
        }
        guard !isStopping else { return }
        updateStatus(.live, "YouTube へ配信中")
        try await runSlot(slot, broadcastID: broadcastID, stream: stream)
    }

    private func runSlot(_ slot: ArchiveSlot, broadcastID: String, stream: YouTubeStream) async throws {
        while !isStopping {
            if Date() >= slot.end {
                log.info("Rotation boundary reached at \(slot.key)")
                updateStatus(.rotating, "アーカイブを確定しています")
                do {
                    try await completeBroadcast(id: broadcastID)
                } catch {
                    await stopFFmpeg()
                    throw error
                }
                await stopFFmpeg()
                return
            }
            try await superviseChildren(stream: stream)
            await sleep(2)
        }
    }

    private func waitForIngestAndGoLive(broadcastID: String, stream: YouTubeStream) async throws {
        let deadline = Date().addingTimeInterval(config.advanced.activeTimeout)
        while !isStopping, Date() < deadline {
            try await superviseChildren(stream: stream)
            if try await youtube.streamStatus(id: stream.id) == "active" {
                if try await youtube.broadcastLifecycle(id: broadcastID) != "live" {
                    try await youtube.transitionBroadcast(id: broadcastID, to: "live")
                }
                log.info("Broadcast \(broadcastID) is live")
                return
            }
            await sleep(5)
        }
        if !isStopping {
            throw YouTubeError(
                "YouTube が \(Int(config.advanced.activeTimeout)) 秒以内に映像を受信できませんでした。カメラの映像を取得できているか go2rtc のプレビューで確認してください。"
            )
        }
    }

    // MARK: - YouTube resources

    private func ensureStream() async throws -> YouTubeStream {
        if let saved = state.stream {
            if try await youtube.streamStatus(id: saved.id) != nil {
                return saved
            }
            log.warning("Saved YouTube stream no longer exists; creating a replacement")
        }
        let stream = try await youtube.createStream(title: "Nest Cam reusable ingest")
        state.stream = stream
        state.broadcast = nil
        saveState()
        log.info("Created reusable YouTube ingest stream \(stream.id)")
        return stream
    }

    func ensureBroadcast(for slot: ArchiveSlot, stream: YouTubeStream) async throws -> (String, String) {
        if let saved = state.broadcast {
            if let lifecycle = try await youtube.broadcastLifecycle(id: saved.id) {
                if saved.slotKey == slot.key, !BroadcastLifecycle.finished.contains(lifecycle) {
                    log.info("Resuming broadcast \(saved.id) in state \(lifecycle)")
                    return (saved.id, lifecycle)
                }
                try await close(broadcastID: saved.id, lifecycle: lifecycle)
            }
            state.broadcast = nil
            saveState()
        }

        let id = try await youtube.createBroadcast(
            title: TitleTemplate.render(config.youtube.titleTemplate, start: slot.start, end: slot.end, timeZone: schedule.timeZone),
            description: config.youtube.description,
            privacy: config.youtube.privacy,
            scheduledStart: max(Date().addingTimeInterval(10), slot.start),
            scheduledEnd: slot.end
        )
        try await youtube.bindBroadcast(id: id, streamID: stream.id)
        state.broadcast = SavedBroadcast(id: id, slotKey: slot.key, slotEnd: slot.end)
        saveState()
        log.info("Created broadcast \(id) for \(slot.key)")
        return (id, "ready")
    }

    private func completeBroadcast(id: String) async throws {
        defer {
            state.broadcast = nil
            saveState()
        }
        try await close(broadcastID: id, lifecycle: try await youtube.broadcastLifecycle(id: id))
    }

    private func close(broadcastID: String, lifecycle: String?) async throws {
        guard let lifecycle else { return }
        if BroadcastLifecycle.streaming.contains(lifecycle) {
            try await youtube.transitionBroadcast(id: broadcastID, to: "complete")
            log.info("Completed broadcast \(broadcastID); YouTube will archive it")
        } else if BroadcastLifecycle.open.contains(lifecycle) {
            try await youtube.deleteBroadcast(id: broadcastID)
            log.info("Deleted unused broadcast \(broadcastID) in state \(lifecycle)")
        }
    }

    // MARK: - Child processes

    private func ensureGo2RTC() async throws {
        if go2rtc?.isRunning == true { return }
        if go2rtc == nil, await Self.go2rtcResponds() {
            throw NestreamError(
                "ポート \(Go2RTC.apiPort) を別のプロセスが使っています。以前の Docker 版 (docker compose) が動いていれば停止してください。"
            )
        }
        updateStatus(.waitingCamera, "go2rtc を起動しています")
        try startGo2RTC()
        for _ in 0..<40 where !isStopping {
            if go2rtc?.isRunning != true {
                throw NestreamError("go2rtc が起動直後に終了しました (code \(go2rtc?.exitCode ?? -1))。ログを確認してください。")
            }
            if await Self.go2rtcResponds() { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if !isStopping {
            throw NestreamError("go2rtc の API が応答しません")
        }
    }

    private func startGo2RTC() throws {
        try Data(Go2RTC.configText(ffmpegPath: ffmpegURL.path).utf8).write(to: paths.go2rtcConfigFile, options: .atomic)
        go2rtc = try ChildProcess(
            name: "go2rtc",
            executable: go2rtcURL,
            arguments: ["-config", paths.go2rtcConfigFile.path],
            environment: Go2RTC.environment(for: config.nest),
            log: log
        )
        log.info("Started go2rtc (pid \(go2rtc!.pid))")
        recordChildren()
    }

    private func ensureFFmpeg(stream: YouTubeStream) async throws {
        if ffmpeg?.isRunning != true {
            try await startFFmpeg(stream: stream)
        }
    }

    private func startFFmpeg(stream: YouTubeStream) async throws {
        await stopFFmpeg()
        ffmpeg = try ChildProcess(
            name: "ffmpeg",
            executable: ffmpegURL,
            arguments: FFmpegCommand.arguments(
                input: Go2RTC.rtspURL,
                output: stream.outputURL(useRTMPS: config.advanced.useRTMPS),
                video: config.video
            ),
            log: log
        )
        log.info("Started FFmpeg in \(config.video.mode.rawValue) mode (pid \(ffmpeg!.pid))")
        recordChildren()
    }

    private func superviseChildren(stream: YouTubeStream) async throws {
        if let go2rtc, !go2rtc.isRunning {
            log.warning("go2rtc exited with code \(go2rtc.exitCode ?? -1); restarting")
            status.go2rtcRestarts += 1
            self.go2rtc = nil
            try await ensureGo2RTC()
        }
        if ffmpeg?.isRunning != true {
            log.warning("FFmpeg exited with code \(ffmpeg?.exitCode.map(String.init) ?? "-"); restarting")
            status.ffmpegRestarts += 1
            writeStatus()
            await sleep(config.advanced.restartDelay)
            if !isStopping {
                try await startFFmpeg(stream: stream)
            }
        }
    }

    private func stopFFmpeg() async {
        await ffmpeg?.stop()
        ffmpeg = nil
    }

    private static func go2rtcResponds() async -> Bool {
        var request = URLRequest(url: Go2RTC.apiURL, timeoutInterval: 2)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let response = try? await URLSession.shared.data(for: request).1
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Remembers child PIDs so that a crashed agent's leftovers can be cleaned up.
    private func recordChildren() {
        let pids = [go2rtc, ffmpeg].compactMap { $0?.pid }.map(String.init).joined(separator: "\n")
        try? Data(pids.utf8).write(to: paths.childPIDFile, options: .atomic)
    }

    private func killStaleChildren() {
        guard let text = try? String(contentsOf: paths.childPIDFile, encoding: .utf8) else { return }
        for pid in text.split(whereSeparator: \.isNewline).compactMap({ Int32($0) }) {
            guard let path = Self.executablePath(of: pid),
                  [go2rtcURL.lastPathComponent, ffmpegURL.lastPathComponent].contains((path as NSString).lastPathComponent)
            else { continue }
            log.warning("Stopping leftover process \(pid) (\(path))")
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: paths.childPIDFile)
    }

    private static func executablePath(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    // MARK: - Lifecycle helpers

    private func shutdown() async {
        log.info("Agent stopping")
        updateStatus(.stopped, "停止処理中")
        if let saved = state.broadcast {
            do {
                try await completeBroadcast(id: saved.id)
            } catch {
                log.error("Could not complete broadcast during shutdown: \(error.localizedDescription)")
            }
        }
        await stopFFmpeg()
        await go2rtc?.stop()
        go2rtc = nil
        try? FileManager.default.removeItem(at: paths.childPIDFile)
        status.broadcastID = nil
        updateStatus(.stopped, "停止しました")
        log.info("Agent stopped")
    }

    private func sleep(_ seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !isStopping, Date() < deadline {
            if Date().timeIntervalSince(lastStatusWrite) >= 5 {
                writeStatus()
            }
            try? await Task.sleep(for: .milliseconds(min(500, max(deadline.timeIntervalSinceNow * 1000, 1))))
        }
    }

    private func updateStatus(_ phase: AgentStatus.Phase, _ message: String) {
        status.phase = phase
        status.message = message
        writeStatus()
    }

    private func writeStatus() {
        status.updatedAt = Date()
        do {
            try statusFile.write(status)
            lastStatusWrite = status.updatedAt
        } catch {
            log.error("Could not write status: \(error.localizedDescription)")
        }
    }

    private static func loadState(from url: URL) -> State {
        guard let data = try? Data(contentsOf: url) else { return State() }
        return (try? AgentStatusFile.decoder.decode(State.self, from: data)) ?? State()
    }

    private func saveState() {
        do {
            try FileManager.default.writePrivateFile(try AgentStatusFile.encoder.encode(state), to: paths.stateFile)
        } catch {
            log.error("Could not save state: \(error.localizedDescription)")
        }
    }
}

extension Supervisor {
    /// Reports an unusable configuration and idles until stopped.
    ///
    /// Exiting would make launchd restart the agent over and over and hide the
    /// reason; staying up keeps the message visible in the app.
    public static func idleWithInvalidConfiguration(_ problems: [String], paths: AppPaths, log: LogFile, stopping: Locked<Bool>) async {
        let message = problems.joined(separator: "\n")
        log.error("Invalid configuration: \(message)")
        var status = AgentStatus(phase: .invalidConfig, message: "設定を確認してください")
        status.lastError = message
        status.lastErrorAt = Date()
        let file = AgentStatusFile(url: paths.statusFile)
        while !stopping.current {
            status.updatedAt = Date()
            try? file.write(status)
            try? await Task.sleep(for: .seconds(5))
        }
        status.phase = .stopped
        status.message = "停止しました"
        try? file.write(status)
    }
}
