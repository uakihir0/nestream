import Foundation

/// A supervised helper process (go2rtc or FFmpeg) whose output goes to the agent log.
/// `Process` is safe to query from any thread; all mutation happens in `init`.
final class ChildProcess: @unchecked Sendable {
    let name: String
    private let process = Process()

    init(name: String, executable: URL, arguments: [String], environment: [String: String] = [:], log: LogFile) throws {
        self.name = name
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let splitter = LineSplitter { line in log.log(.info, line, source: name) }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                splitter.flush()
            } else {
                splitter.append(data)
            }
        }
        try process.run()
    }

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }
    var exitCode: Int32? { process.isRunning ? nil : process.terminationStatus }

    /// Sends SIGTERM without waiting for the process to exit.
    func terminate() {
        if process.isRunning { process.terminate() }
    }

    /// Sends SIGTERM, then SIGKILL if the process does not exit within `timeout`.
    func stop(timeout: Duration = .seconds(10)) async {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = ContinuousClock.now + timeout
        while process.isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }
}

private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let emit: (String) -> Void

    init(emit: @escaping (String) -> Void) {
        self.emit = emit
    }

    func append(_ data: Data) {
        let lines: [String] = lock.withLock {
            buffer.append(data)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
        lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.forEach(emit)
    }

    func flush() {
        let rest = lock.withLock { () -> String in
            defer { buffer.removeAll() }
            return String(decoding: buffer, as: UTF8.self)
        }
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { emit(rest) }
    }
}

/// Finds the external programs the agent depends on.
public enum Executables {
    public static let ffmpegCandidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]

    public static func ffmpeg(configuredPath: String) -> URL? {
        let configured = configuredPath.trimmed
        if !configured.isEmpty {
            let url = URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
            return isExecutable(url) ? url : nil
        }
        return firstExecutable(ffmpegCandidates + searchPath("ffmpeg"))
    }

    public static func go2rtc(paths: AppPaths) -> URL? {
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment["NESTREAM_GO2RTC"] {
            candidates.append(override)
        }
        candidates.append(paths.installedGo2RTC.path)
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("go2rtc").path)
        }
        return firstExecutable(candidates + searchPath("go2rtc"))
    }

    static func searchPath(_ name: String) -> [String] {
        (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/\(name)" }
    }

    static func firstExecutable(_ paths: [String]) -> URL? {
        paths.map { URL(fileURLWithPath: $0) }.first(where: isExecutable)
    }

    static func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }
}
