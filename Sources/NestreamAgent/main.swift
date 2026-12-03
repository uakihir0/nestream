import Foundation
import NestreamCore

// nestream-agent: launchd から常駐起動される配信エージェント。
//
//   nestream-agent start      launchd に登録して常駐配信を始める (ログイン時も自動起動)
//   nestream-agent stop       配信枠を確定して停止し、launchd から登録解除する
//   nestream-agent status     現在の状態を表示する
//   nestream-agent check      設定と依存ファイルを確認する
//   nestream-agent authorize  ブラウザで YouTube を認証し、Refresh Token を保存する
//   nestream-agent run        フォアグラウンドで配信する (launchd が使う)

let paths = AppPaths.standard
let arguments = CommandLine.arguments.dropFirst()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("nestream-agent: \(message)\n".utf8))
    exit(1)
}

func loadConfig() -> NestreamConfig {
    do {
        return try ConfigStore.load(paths: paths)
    } catch {
        fail("設定を読み込めません (\(paths.configFile.path)): \(error.localizedDescription)")
    }
}

/// Turns SIGTERM / SIGINT into a cooperative stop request.
func onTermination(_ handler: @escaping @Sendable () -> Void) -> [DispatchSourceSignal] {
    [SIGTERM, SIGINT].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
        source.setEventHandler(handler: handler)
        source.resume()
        return source
    }
}

func run() async {
    try? paths.createDirectories()
    let log = LogFile(url: paths.agentLog)
    let config = loadConfig()
    let stopping = Locked(false)

    var problems = config.problems()
    let ffmpeg = Executables.ffmpeg(configuredPath: config.advanced.ffmpegPath)
    let go2rtc = Executables.go2rtc(paths: paths)
    if ffmpeg == nil {
        problems.append("FFmpeg が見つかりません。`brew install ffmpeg` でインストールしてください。")
    }
    if go2rtc == nil {
        problems.append("go2rtc が見つかりません。アプリを開き直すか scripts/fetch-go2rtc.sh を実行してください。")
    }
    guard problems.isEmpty, let ffmpeg, let go2rtc else {
        let sources = onTermination { stopping.set(true) }
        await Supervisor.idleWithInvalidConfiguration(problems, paths: paths, log: log, stopping: stopping)
        withExtendedLifetime(sources) {}
        return
    }

    let supervisor = Supervisor(config: config, paths: paths, log: log, ffmpegURL: ffmpeg, go2rtcURL: go2rtc)
    let sources = onTermination {
        log.info("Received termination signal")
        supervisor.requestStop()
    }
    await supervisor.run()
    withExtendedLifetime(sources) {}
}

func check() {
    let config = loadConfig()
    var ok = true
    func report(_ success: Bool, _ label: String, _ detail: String) {
        ok = ok && success
        print("\(success ? "✓" : "✗") \(label): \(detail)")
    }
    report(FileManager.default.fileExists(atPath: paths.configFile.path), "設定", paths.configFile.path)
    for problem in config.problems() {
        report(false, "設定", problem)
    }
    let ffmpeg = Executables.ffmpeg(configuredPath: config.advanced.ffmpegPath)
    report(ffmpeg != nil, "FFmpeg", ffmpeg?.path ?? "見つかりません (brew install ffmpeg)")
    let go2rtc = Executables.go2rtc(paths: paths)
    report(go2rtc != nil, "go2rtc", go2rtc?.path ?? "見つかりません (scripts/fetch-go2rtc.sh)")
    exit(ok ? 0 : 1)
}

func authorize() async {
    var config = loadConfig()
    guard config.hasYouTubeClient else {
        fail("先に config.json へ YouTube の clientID と clientSecret を設定してください")
    }
    let authorizer = YouTubeAuthorizer(clientID: config.youtube.clientID, clientSecret: config.youtube.clientSecret)
    do {
        let token = try await authorizer.authorize { url in
            print("ブラウザで次の URL を開いて認証してください:\n\n\(url.absoluteString)\n")
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [url.absoluteString]
            try? open.run()
        }
        config.youtube.refreshToken = token
        try ConfigStore.save(config, paths: paths)
        print("Refresh Token を \(paths.configFile.path) に保存しました")
    } catch {
        fail(error.localizedDescription)
    }
}

func start() {
    let config = loadConfig()
    let problems = config.problems()
    guard problems.isEmpty else { fail(problems.joined(separator: "\n")) }
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail("実行ファイルの場所が不明です") }
    do {
        try AgentInstaller.install(
            from: .init(agent: executable, go2rtc: Executables.go2rtc(paths: paths)),
            paths: paths
        )
        try LaunchAgent(paths: paths).install()
        print("配信を開始しました。ログ: \(paths.agentLog.path)")
    } catch {
        fail(error.localizedDescription)
    }
}

func stop() {
    do {
        try LaunchAgent(paths: paths).uninstall()
        print("配信を停止しました")
    } catch {
        fail(error.localizedDescription)
    }
}

func printStatus() {
    switch LaunchAgent(paths: paths).state() {
    case .notInstalled: print("launchd: 未登録 (停止中)")
    case .waiting(let code): print("launchd: 再起動待ち (last exit \(code.map(String.init) ?? "-"))")
    case .running(let pid): print("launchd: 実行中 (pid \(pid))")
    }
    guard let status = AgentStatusFile(url: paths.statusFile).read() else { return }
    print("状態: \(status.phase.rawValue) - \(status.message) (更新 \(status.updatedAt.formatted()))")
    if let url = status.watchURL { print("配信: \(url.absoluteString)") }
    if let error = status.lastError { print("最後のエラー: \(error)") }
}

switch arguments.first ?? "run" {
case "run": await run()
case "start": start()
case "stop": stop()
case "status": printStatus()
case "check": check()
case "authorize": await authorize()
default:
    fail("unknown command \(arguments.first!). Use start, stop, status, check, authorize or run.")
}
