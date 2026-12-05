import Darwin
import Foundation

/// Remembers helper processes started by the app so they can be stopped even
/// if the app quits or crashes before stopping them itself.
enum PIDFile {
    static func record(_ processes: [ChildProcess?], at url: URL) {
        let pids = processes.compactMap { $0?.pid }.map(String.init).joined(separator: "\n")
        try? Data(pids.utf8).write(to: url, options: .atomic)
    }

    /// Sends SIGTERM to recorded go2rtc / FFmpeg processes that are still alive.
    static func killLeftovers(at url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for pid in text.split(whereSeparator: \.isNewline).compactMap({ Int32($0) }) {
            guard let path = ProcessInfo.executablePath(of: pid),
                  case let name = (path as NSString).lastPathComponent,
                  name.hasPrefix("go2rtc") || name == "ffmpeg"
            else { continue }
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: url)
    }
}

extension ProcessInfo {
    static func executablePath(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }
}
