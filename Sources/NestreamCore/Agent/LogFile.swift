import Foundation

/// Append-only log with simple size-based rotation (`agent.log`, `agent.log.1`, ...).
///
/// launchd does not rotate logs, so the agent manages its own file.
public final class LogFile: @unchecked Sendable {
    public enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    private let url: URL
    private let maxBytes: Int
    private let keep: Int
    private let echo: Bool
    private let lock = NSLock()
    private var handle: FileHandle?
    private var size = 0
    private let formatter: DateFormatter

    public init(url: URL, maxBytes: Int = 5 * 1024 * 1024, keep: Int = 3, echo: Bool = isatty(STDERR_FILENO) != 0) {
        self.url = url
        self.maxBytes = maxBytes
        self.keep = keep
        self.echo = echo
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    public func log(_ level: Level, _ message: String, source: String = "agent") {
        let stamp = lock.withLock { formatter.string(from: Date()) }
        let text = message
            .split(whereSeparator: \.isNewline)
            .map { "\(stamp) \(level.rawValue) [\(source)] \($0)\n" }
            .joined()
        guard !text.isEmpty else { return }
        write(text)
    }

    public func info(_ message: String) { log(.info, message) }
    public func warning(_ message: String) { log(.warning, message) }
    public func error(_ message: String) { log(.error, message) }

    private func write(_ text: String) {
        let data = Data(text.utf8)
        lock.lock()
        defer { lock.unlock() }
        if echo {
            FileHandle.standardError.write(data)
        }
        do {
            if handle == nil { try open() }
            if size + data.count > maxBytes {
                try rotate()
            }
            handle?.write(data)
            size += data.count
        } catch {
            FileHandle.standardError.write(Data("log write failed: \(error)\n".utf8))
        }
    }

    private func open() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        size = Int(try handle.seekToEnd())
        self.handle = handle
    }

    private func rotate() throws {
        try handle?.close()
        handle = nil
        let fileManager = FileManager.default
        for index in stride(from: keep - 1, through: 1, by: -1) {
            let older = url.appendingPathExtension("\(index + 1)")
            let newer = url.appendingPathExtension("\(index)")
            try? fileManager.removeItem(at: older)
            try? fileManager.moveItem(at: newer, to: older)
        }
        try? fileManager.moveItem(at: url, to: url.appendingPathExtension("1"))
        try open()
    }
}

/// Reads the tail of the agent log for display in the app.
public enum LogReader {
    public static func tail(of url: URL, maxLines: Int = 400, maxBytes: Int = 256 * 1024) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines.suffix(maxLines).map(String.init)
    }
}
