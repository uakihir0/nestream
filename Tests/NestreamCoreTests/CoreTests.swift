import Foundation
import XCTest
@testable import NestreamCore

private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

private func utc(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

final class ScheduleTests: XCTestCase {
    let schedule = RotationSchedule(timeZone: tokyo)

    func testBeforeFirstBoundaryUsesPreviousEvening() {
        let slot = schedule.slot(containing: utc("2026-08-11T16:00:00Z")) // 01:00 JST
        XCTAssertEqual(slot.key, "2026-08-11T18:00:00+09:00")
        XCTAssertEqual(slot.end, utc("2026-08-11T17:00:00Z"))
    }

    func testExactBoundaryStartsNewSlot() {
        let slot = schedule.slot(containing: utc("2026-08-11T17:00:00Z")) // 02:00 JST
        XCTAssertEqual(slot.key, "2026-08-12T02:00:00+09:00")
        XCTAssertEqual(slot.end, utc("2026-08-12T01:00:00Z"))
    }

    func testDaytimeSlot() {
        let slot = schedule.slot(containing: utc("2026-08-12T05:30:00Z")) // 14:30 JST
        XCTAssertEqual(slot.key, "2026-08-12T10:00:00+09:00")
        XCTAssertEqual(slot.progress(at: utc("2026-08-12T05:00:00Z")), 0.5, accuracy: 0.0001)
    }

    func testEveningSlotRollsToNextDay() {
        let slot = schedule.slot(containing: utc("2026-08-12T12:00:00Z")) // 21:00 JST
        XCTAssertEqual(slot.key, "2026-08-12T18:00:00+09:00")
        XCTAssertEqual(slot.end, utc("2026-08-12T17:00:00Z"))
    }
}

final class TitleTemplateTests: XCTestCase {
    func testDefaultTemplateMatchesPythonOutput() {
        let title = TitleTemplate.render(
            NestreamConfig.YouTube.defaultTitleTemplate,
            start: utc("2026-08-12T01:00:00Z"),
            end: utc("2026-08-12T09:00:00Z"),
            timeZone: tokyo
        )
        XCTAssertEqual(title, "Nest Cam 2026-08-12 10:00 - 18:00")
    }

    func testDirectivesAndLiterals() {
        let title = TitleTemplate.render(
            "{start:%a %b %e %I%p %%} / {end}",
            start: utc("2026-08-12T01:00:00Z"),
            end: utc("2026-08-12T09:00:00Z"),
            timeZone: tokyo
        )
        XCTAssertEqual(title, "Wed Aug 12 10AM % / 2026-08-12 18:00")
    }

    func testValidation() {
        XCTAssertNil(TitleTemplate.validate("Cam {start:%H} {end:%H}"))
        XCTAssertNotNil(TitleTemplate.validate("Cam {camera}"))
    }
}

final class ConfigTests: XCTestCase {
    func testDecodesPartialJSONWithDefaults() throws {
        let json = #"{"youtube": {"clientID": "id"}, "video": {"mode": "transcode"}}"#
        let config = try JSONDecoder().decode(NestreamConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.youtube.clientID, "id")
        XCTAssertEqual(config.youtube.privacy, .unlisted)
        XCTAssertEqual(config.video.mode, .transcode)
        XCTAssertEqual(config.video.videoBitrate, "4000k")
        XCTAssertEqual(config.advanced.timeZone, "Asia/Tokyo")
    }

    func testRoundTrip() throws {
        var config = NestreamConfig()
        config.nest.clientID = "client"
        config.youtube.description = "line one\nline two"
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(NestreamConfig.self, from: data), config)
    }

    func testMigratesLegacyEnvironmentFile() throws {
        let env = DotEnv.parse("""
            # comment
            NEST_CLIENT_ID="nest id"
            YOUTUBE_REFRESH_TOKEN=1//token
            YOUTUBE_PRIVACY_STATUS="private"
            YOUTUBE_DESCRIPTION="a\\nb \\"q\\" \\$5"
            VIDEO_MODE=transcode
            YOUTUBE_USE_RTMPS=false
            """)
        let config = NestreamConfig(environment: env)
        XCTAssertEqual(config.nest.clientID, "nest id")
        XCTAssertEqual(config.youtube.refreshToken, "1//token")
        XCTAssertEqual(config.youtube.privacy, .private)
        XCTAssertEqual(config.youtube.description, "a\nb \"q\" $5")
        XCTAssertEqual(config.video.mode, .transcode)
        XCTAssertFalse(config.advanced.useRTMPS)
    }

    func testProblems() {
        var config = NestreamConfig()
        XCTAssertTrue(config.problems().first?.hasPrefix("未入力") == true)
        config.nest = .filled
        config.youtube.clientID = "id"
        config.youtube.clientSecret = "secret"
        config.youtube.refreshToken = "token"
        XCTAssertEqual(config.problems(), [])
        config.video.audioBitrate = "loud"
        config.advanced.timeZone = "Mars/Olympus"
        XCTAssertEqual(config.problems().count, 2)
    }

    func testStoreLoadsLegacyEnvAndWritesPrivateJSON() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try FileManager.default.createDirectory(
            at: paths.legacyEnvironmentFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try "NEST_DEVICE_ID=device\n".write(to: paths.legacyEnvironmentFile, atomically: true, encoding: .utf8)

        XCTAssertEqual(try ConfigStore.load(paths: paths).nest.deviceID, "device")
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }
}

final class FFmpegTests: XCTestCase {
    func testCopyMode() {
        let arguments = FFmpegCommand.arguments(input: "rtsp://in", output: "rtmps://out", video: .init())
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-c:v")! + 1], "copy")
        XCTAssertFalse(arguments.contains("libx264"))
        XCTAssertEqual(arguments.last, "rtmps://out")
    }

    func testTranscodeMode() {
        var video = NestreamConfig.Video()
        video.mode = .transcode
        video.videoBitrate = "6M"
        let arguments = FFmpegCommand.arguments(input: "rtsp://in", output: "rtmps://out", video: video)
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-c:v")! + 1], "libx264")
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-bufsize")! + 1], "12M")
    }

    func testBitrate() {
        XCTAssertEqual(Bitrate.doubled("4000k"), "8000k")
        XCTAssertEqual(Bitrate.doubled("2500000"), "5000000")
        XCTAssertTrue(Bitrate.isValid("128k"))
        XCTAssertFalse(Bitrate.isValid("4.5M"))
    }

    func testOutputURL() {
        let stream = YouTubeStream(id: "s", streamName: "key", ingestionAddress: "rtmp://a.rtmp.youtube.com/live2/")
        XCTAssertEqual(stream.outputURL(useRTMPS: true), "rtmps://a.rtmps.youtube.com:443/live2/key")
        XCTAssertEqual(stream.outputURL(useRTMPS: false), "rtmp://a.rtmp.youtube.com/live2/key")
    }
}

final class AgentStatusTests: XCTestCase {
    func testRoundTripAndUnknownPhase() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = AgentStatusFile(url: url)
        var status = AgentStatus(phase: .live, message: "配信中")
        status.broadcastID = "abc"
        try file.write(status)
        XCTAssertEqual(file.read()?.phase, .live)
        XCTAssertEqual(file.read()?.watchURL?.absoluteString, "https://www.youtube.com/watch?v=abc")

        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"live\"", with: "\"future\"")
        try text.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(file.read()?.phase, .unknown)
    }

    func testStaleness() {
        let status = AgentStatus(now: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(status.isStale(at: Date(timeIntervalSince1970: 30)))
        XCTAssertTrue(status.isStale(at: Date(timeIntervalSince1970: 300)))
    }
}

final class LaunchAgentTests: XCTestCase {
    func testPropertyList() {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/nestream"))
        let plist = LaunchAgent(paths: paths).propertyList()
        XCTAssertEqual(plist["Label"] as? String, LaunchAgent.label)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/tmp/nestream/bin/nestream-agent", "run"])
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["ExitTimeOut"] as? Int, 60)
    }

    func testParsesLaunchctlPrint() {
        XCTAssertEqual(
            LaunchAgent.parse(printOutput: "\tstate = running\n\tpid = 4242\n"),
            .running(pid: 4242)
        )
        XCTAssertEqual(
            LaunchAgent.parse(printOutput: "\tstate = not running\n\tlast exit code = 1\n"),
            .waiting(lastExitCode: 1)
        )
        XCTAssertEqual(
            LaunchAgent.parse(printOutput: "\tstate = spawn scheduled\n\tlast exit code = (never exited)\n"),
            .waiting(lastExitCode: nil)
        )
    }
}

final class LogTests: XCTestCase {
    func testRotationAndTail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("agent.log")
        let log = LogFile(url: url, maxBytes: 200, keep: 2, echo: false)
        for index in 0..<20 {
            log.info("line \(index)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
        XCTAssertEqual(LogReader.tail(of: url, maxLines: 1).first?.hasSuffix("[agent] line 19"), true)
    }
}

final class LoopbackServerTests: XCTestCase {
    func testCapturesCallbackQuery() async throws {
        let server = LoopbackServer(expectedState: "xyz")
        let port = try await server.start()
        async let query = server.waitForCallback()
        let url = URL(string: "http://127.0.0.1:\(port)/callback?code=abc&state=xyz")!
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let result = try await query
        XCTAssertEqual(result["code"], "abc")
        server.stop()
    }

    func testParsesRequestLine() {
        XCTAssertEqual(
            LoopbackServer.query(fromRequest: "GET /callback?code=a%2Fb&state=s HTTP/1.1\r\nHost: x\r\n\r\n"),
            ["code": "a/b", "state": "s"]
        )
    }
}

// MARK: - Supervisor broadcast handling

private actor FakeYouTube: YouTubeAPI {
    var broadcasts: [String: String]
    var calls: [String] = []

    init(broadcasts: [String: String] = [:]) {
        self.broadcasts = broadcasts
    }

    func createStream(title: String) async throws -> YouTubeStream {
        YouTubeStream(id: "stream", streamName: "key", ingestionAddress: "rtmp://x")
    }
    func streamStatus(id: String) async throws -> String? { "inactive" }
    func createBroadcast(title: String, description: String, privacy: PrivacyStatus, scheduledStart: Date, scheduledEnd: Date) async throws -> String {
        calls.append("create \(title)")
        broadcasts["new"] = "ready"
        return "new"
    }
    func bindBroadcast(id: String, streamID: String) async throws { calls.append("bind \(id) \(streamID)") }
    func broadcastLifecycle(id: String) async throws -> String? { broadcasts[id] }
    func transitionBroadcast(id: String, to status: String) async throws {
        calls.append("transition \(id) \(status)")
        broadcasts[id] = status
    }
    func deleteBroadcast(id: String) async throws {
        calls.append("delete \(id)")
        broadcasts[id] = nil
    }
}

final class SupervisorTests: XCTestCase {
    private var paths: AppPaths!
    private let stream = YouTubeStream(id: "stream", streamName: "key", ingestionAddress: "rtmp://x")
    private let slot = RotationSchedule(timeZone: tokyo).slot(containing: Date())

    override func setUpWithError() throws {
        paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try paths.createDirectories()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: paths.root)
    }

    private func makeSupervisor(_ youtube: FakeYouTube, saved: Supervisor.SavedBroadcast?) throws -> Supervisor {
        if let saved {
            let state = Supervisor.State(stream: stream, broadcast: saved)
            try AgentStatusFile.encoder.encode(state).write(to: paths.stateFile)
        }
        var config = NestreamConfig()
        config.nest = .filled
        return Supervisor(
            config: config,
            paths: paths,
            log: LogFile(url: paths.agentLog, echo: false),
            ffmpegURL: URL(fileURLWithPath: "/usr/bin/true"),
            go2rtcURL: URL(fileURLWithPath: "/usr/bin/true"),
            youtube: youtube
        )
    }

    func testResumesBroadcastOfSameSlot() async throws {
        let youtube = FakeYouTube(broadcasts: ["old": "live"])
        let supervisor = try makeSupervisor(youtube, saved: .init(id: "old", slotKey: slot.key, slotEnd: slot.end))
        let (id, lifecycle) = try await supervisor.ensureBroadcast(for: slot, stream: stream)
        XCTAssertEqual(id, "old")
        XCTAssertEqual(lifecycle, "live")
        let calls = await youtube.calls
        XCTAssertEqual(calls, [])
    }

    func testCompletesLiveBroadcastOfPreviousSlot() async throws {
        let youtube = FakeYouTube(broadcasts: ["old": "live"])
        let supervisor = try makeSupervisor(youtube, saved: .init(id: "old", slotKey: "previous", slotEnd: slot.start))
        let (id, _) = try await supervisor.ensureBroadcast(for: slot, stream: stream)
        XCTAssertEqual(id, "new")
        let calls = await youtube.calls
        XCTAssertEqual(calls.first, "transition old complete")
        XCTAssertTrue(calls.contains("bind new stream"))
    }

    func testDeletesUnusedBroadcastOfPreviousSlot() async throws {
        let youtube = FakeYouTube(broadcasts: ["old": "ready"])
        let supervisor = try makeSupervisor(youtube, saved: .init(id: "old", slotKey: "previous", slotEnd: slot.start))
        _ = try await supervisor.ensureBroadcast(for: slot, stream: stream)
        let calls = await youtube.calls
        XCTAssertEqual(calls.first, "delete old")
    }

    func testPersistsNewBroadcast() async throws {
        let supervisor = try makeSupervisor(FakeYouTube(), saved: nil)
        _ = try await supervisor.ensureBroadcast(for: slot, stream: stream)
        let state = try AgentStatusFile.decoder.decode(Supervisor.State.self, from: Data(contentsOf: paths.stateFile))
        XCTAssertEqual(state.broadcast?.id, "new")
        XCTAssertEqual(state.broadcast?.slotKey, slot.key)
    }

    func testRetryDelayBacksOffAndCaps() {
        XCTAssertEqual([1, 2, 3].map { Supervisor.retryDelay(base: 5, failures: $0) }, [5, 10, 20])
        XCTAssertEqual(Supervisor.retryDelay(base: 5, failures: 20), Supervisor.maxRetryDelay)
    }
}

private extension NestreamConfig.Nest {
    static var filled: Self {
        var nest = Self()
        nest.clientID = "id"
        nest.clientSecret = "secret"
        nest.refreshToken = "token"
        nest.projectID = "project"
        nest.deviceID = "device"
        return nest
    }
}
