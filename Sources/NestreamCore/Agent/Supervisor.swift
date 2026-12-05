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
        /// The last broadcast announced on Discord, so a restart does not post it again.
        var notifiedBroadcastID: String?
    }

    /// Wait for the next slot instead of starting a broadcast this close to a boundary.
    static let rotationGuard: TimeInterval = 30
    static let maxRetryDelay: TimeInterval = 120
    /// How often YouTube's stream health is checked while live (1 quota unit each).
    static let healthCheckInterval: TimeInterval = 60
    /// Consecutive unhealthy reports before FFmpeg is reconnected.
    static let unhealthyReportsBeforeReconnect = 2
    /// How often the camera resolution is checked while FFmpeg sends less than Full HD.
    static let resolutionCheckInterval: TimeInterval = 20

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
    /// Holds the Nest session open so it stays at full resolution between FFmpeg runs.
    private var keepAlive: ChildProcess?
    private var lastKeepAliveStart = Date.distantPast
    /// The camera stream has reached its full resolution since the session started.
    private var cameraReady = false
    /// Largest frame seen during this run, for cameras that never reach Full HD.
    private var bestFrameSize: FrameSize?
    private var nextHealthCheck = Date.distantPast
    private var unhealthyReports = 0
    /// Resolution the camera had when FFmpeg started. YouTube keeps the quality of the
    /// first frames, so a later increase needs an FFmpeg reconnect to take effect.
    private var streamingFrameSize: FrameSize?
    private var nextResolutionCheck = Date.distantPast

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
        try ensureKeepAlive()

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
        await announce(broadcastID: broadcastID, slot: slot)
        try await runSlot(slot, broadcastID: broadcastID, stream: stream)
    }

    /// Posts the new watch URL to Discord once per broadcast. Failures never stop streaming.
    private func announce(broadcastID: String, slot: ArchiveSlot) async {
        guard state.notifiedBroadcastID != broadcastID,
              let webhook = DiscordWebhook(config.notifications.discordWebhookURL)
        else { return }
        state.notifiedBroadcastID = broadcastID
        saveState()
        let message = BroadcastNotice.liveMessage(
            title: TitleTemplate.render(config.youtube.titleTemplate, start: slot.start, end: slot.end, timeZone: schedule.timeZone),
            broadcastID: broadcastID,
            start: slot.start,
            end: slot.end,
            timeZone: schedule.timeZone,
            privacy: config.youtube.privacy
        )
        do {
            try await webhook.post(message)
            log.info("Posted broadcast \(broadcastID) to Discord")
        } catch {
            log.warning("Could not post to Discord: \(error.localizedDescription)")
        }
    }

    private func runSlot(_ slot: ArchiveSlot, broadcastID: String, stream: YouTubeStream) async throws {
        scheduleHealthCheck(after: Self.healthCheckInterval)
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
            try await checkStreamHealth(stream)
            try await checkResolutionUpgrade(stream)
            await sleep(2)
        }
    }

    /// Nest sometimes takes longer than the warm-up to raise the resolution. When it
    /// does, reconnect FFmpeg so that YouTube switches to the higher quality.
    private func checkResolutionUpgrade(_ stream: YouTubeStream) async throws {
        guard let sending = streamingFrameSize, !CameraWarmUp.isFull(sending),
              Date() >= nextResolutionCheck
        else { return }
        nextResolutionCheck = Date().addingTimeInterval(Self.resolutionCheckInterval)
        guard let current = await Go2RTC.frameSize(.agent), current.pixels > sending.pixels else { return }

        log.info("Camera reached \(current) (sending \(sending)); reconnecting FFmpeg for the higher resolution")
        bestFrameSize = current
        streamingFrameSize = current
        cameraReady = true
        try await startFFmpeg(stream: stream)
    }

    private func scheduleHealthCheck(after interval: TimeInterval) {
        nextHealthCheck = Date().addingTimeInterval(interval)
        unhealthyReports = 0
    }

    /// FFmpeg can keep running while YouTube no longer accepts the video (for example
    /// after a timestamp jump), so watch YouTube's own report and reconnect when needed.
    private func checkStreamHealth(_ stream: YouTubeStream) async throws {
        guard Date() >= nextHealthCheck else { return }
        nextHealthCheck = Date().addingTimeInterval(Self.healthCheckInterval)
        guard let health = try? await youtube.streamHealth(id: stream.id) else { return }
        guard health.needsReconnect else {
            unhealthyReports = 0
            return
        }
        unhealthyReports += 1
        let summary = ([health.streamStatus] + health.issues).joined(separator: ", ")
        log.warning("YouTube reports the stream as unhealthy (\(summary)); check \(unhealthyReports)/\(Self.unhealthyReportsBeforeReconnect)")
        guard unhealthyReports >= Self.unhealthyReportsBeforeReconnect else { return }

        log.warning("Reconnecting FFmpeg because YouTube is not using the video")
        status.ffmpegRestarts += 1
        status.lastError = "YouTube が映像を受け付けていなかったため、FFmpeg を再接続しました（\(summary)）"
        status.lastErrorAt = Date()
        writeStatus()
        try await startFFmpeg(stream: stream)
        // 再接続直後は YouTube の報告が古いままなので、しばらく待ってから再び確認する。
        scheduleHealthCheck(after: Self.healthCheckInterval * 2)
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
        let language = config.youtube.audioLanguage.trimmed
        if !language.isEmpty {
            // 自動字幕のための設定なので、失敗しても配信は続ける。
            do {
                try await youtube.setVideoLanguage(id: id, language: language)
                log.info("Set the audio language of \(id) to \(language)")
            } catch {
                log.warning("Could not set the audio language: \(error.localizedDescription)")
            }
        }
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
        if go2rtc == nil, await Go2RTC.responds(.agent) {
            throw NestreamError(
                "ポート \(Go2RTC.apiPort) を別のプロセスが使っています。そのプロセスを停止してください。"
            )
        }
        updateStatus(.waitingCamera, "go2rtc を起動しています")
        cameraReady = false
        try startGo2RTC()
        for _ in 0..<40 where !isStopping {
            if go2rtc?.isRunning != true {
                throw NestreamError("go2rtc が起動直後に終了しました (code \(go2rtc?.exitCode ?? -1))。ログを確認してください。")
            }
            if await Go2RTC.responds(.agent) { return }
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
        await waitForCameraWarmUp()
        guard !isStopping else { return }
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
        if keepAlive?.isRunning != true {
            // カメラとの接続が切れた可能性があるので、次の FFmpeg 起動前に画質を確かめ直す。
            cameraReady = false
            if Date().timeIntervalSince(lastKeepAliveStart) >= config.advanced.restartDelay {
                log.warning("Camera keep-alive exited with code \(keepAlive?.exitCode.map(String.init) ?? "-"); restarting")
                try ensureKeepAlive()
            }
        }
        if ffmpeg?.isRunning != true {
            log.warning("FFmpeg exited with code \(ffmpeg?.exitCode.map(String.init) ?? "-"); restarting")
            status.ffmpegRestarts += 1
            cameraReady = false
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

    private func ensureKeepAlive() throws {
        if keepAlive?.isRunning == true { return }
        keepAlive = try ChildProcess(
            name: "keepalive",
            executable: ffmpegURL,
            arguments: FFmpegCommand.keepAliveArguments(input: Go2RTC.rtspURL),
            log: log
        )
        lastKeepAliveStart = Date()
        log.info("Started camera keep-alive (pid \(keepAlive!.pid))")
        recordChildren()
    }

    /// Waits until the camera delivers its full resolution, so that YouTube
    /// ingests the stream at its best quality from the first frame.
    private func waitForCameraWarmUp() async {
        guard !cameraReady else { return }
        let previous = (status.phase, status.message)
        updateStatus(.waitingCamera, "カメラの映像が最高画質になるのを待っています")
        defer { updateStatus(previous.0, previous.1) }

        let deadline = Date().addingTimeInterval(CameraWarmUp.timeout)
        var first: FrameSize?
        var latest: FrameSize?
        var reached = false
        while !isStopping, Date() < deadline {
            if let size = await Go2RTC.frameSize(.agent) {
                latest = size
                if CameraWarmUp.isReady(first: first, current: size, best: bestFrameSize) {
                    reached = true
                    break
                }
                first = first ?? size
            }
            await sleep(CameraWarmUp.pollInterval)
        }
        guard !isStopping else { return }
        switch (latest, reached) {
        case (let size?, true): log.info("Camera stream is at \(size)")
        case (let size?, false): log.warning("Camera stayed at \(size) for \(Int(CameraWarmUp.timeout))s; streaming at that resolution")
        case (nil, _): log.warning("No camera frame within \(Int(CameraWarmUp.timeout))s; starting FFmpeg anyway")
        }
        if let latest, latest.pixels > (bestFrameSize?.pixels ?? 0) {
            bestFrameSize = latest
        }
        streamingFrameSize = latest
        nextResolutionCheck = Date().addingTimeInterval(Self.resolutionCheckInterval)
        cameraReady = true
    }

    /// Remembers child PIDs so that a crashed agent's leftovers can be cleaned up.
    private func recordChildren() {
        let pids = [go2rtc, keepAlive, ffmpeg].compactMap { $0?.pid }.map(String.init).joined(separator: "\n")
        try? Data(pids.utf8).write(to: paths.childPIDFile, options: .atomic)
    }

    private func killStaleChildren() {
        guard let text = try? String(contentsOf: paths.childPIDFile, encoding: .utf8) else { return }
        for pid in text.split(whereSeparator: \.isNewline).compactMap({ Int32($0) }) {
            guard let path = ProcessInfo.executablePath(of: pid),
                  [go2rtcURL.lastPathComponent, ffmpegURL.lastPathComponent].contains((path as NSString).lastPathComponent)
            else { continue }
            log.warning("Stopping leftover process \(pid) (\(path))")
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: paths.childPIDFile)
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
        await keepAlive?.stop()
        keepAlive = nil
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
