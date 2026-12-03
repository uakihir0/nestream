import Foundation

/// Snapshot written by the agent to `status.json` and displayed by the app.
/// It never contains secrets such as the stream key.
public struct AgentStatus: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case starting
        case waitingCamera = "waiting_camera"
        case preparing
        case waitingIngest = "waiting_ingest"
        case live
        case rotating
        case retrying
        case invalidConfig = "invalid_config"
        case stopped
        case unknown

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Phase(rawValue: raw) ?? .unknown
        }
    }

    public var phase: Phase
    public var message: String
    public var pid: Int32
    public var startedAt: Date
    public var updatedAt: Date
    public var slotStart: Date?
    public var slotEnd: Date?
    public var broadcastID: String?
    public var ffmpegRestarts: Int
    public var go2rtcRestarts: Int
    public var lastError: String?
    public var lastErrorAt: Date?

    public init(phase: Phase = .starting, message: String = "", pid: Int32 = getpid(), now: Date = Date()) {
        self.phase = phase
        self.message = message
        self.pid = pid
        self.startedAt = now
        self.updatedAt = now
        self.ffmpegRestarts = 0
        self.go2rtcRestarts = 0
    }

    public var watchURL: URL? {
        broadcastID.flatMap { URL(string: "https://www.youtube.com/watch?v=\($0)") }
    }

    public var studioURL: URL? {
        broadcastID.flatMap { URL(string: "https://studio.youtube.com/video/\($0)/livestreaming") }
    }

    /// The agent refreshes the file every few seconds; older data means it is hung.
    public func isStale(at date: Date = Date()) -> Bool {
        date.timeIntervalSince(updatedAt) > 90
    }
}

/// Reads and writes `status.json`.
public struct AgentStatusFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() -> AgentStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(AgentStatus.self, from: data)
    }

    public func write(_ status: AgentStatus) throws {
        try FileManager.default.writePrivateFile(try Self.encoder.encode(status), to: url)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
