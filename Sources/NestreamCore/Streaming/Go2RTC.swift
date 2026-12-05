import Foundation
import ImageIO

/// Configuration for the bundled go2rtc, which turns the Nest WebRTC feed into local RTSP.
public enum Go2RTC {
    /// Loopback ports of one go2rtc instance.
    public struct Ports: Sendable, Equatable {
        public let api: Int
        public let rtsp: Int

        /// Used by the agent while streaming.
        public static let agent = Ports(api: 1984, rtsp: 8554)
        /// Used by the app to show the camera while the agent is stopped.
        public static let preview = Ports(api: 1985, rtsp: 8555)

        public var rtspURL: String { "rtsp://127.0.0.1:\(rtsp)/\(streamName)" }
        public var webURL: URL { URL(string: "http://127.0.0.1:\(api)/")! }
        public var apiURL: URL { URL(string: "http://127.0.0.1:\(api)/api")! }
        /// JPEG of the latest keyframe (go2rtc decodes it with FFmpeg).
        public var snapshotURL: URL { URL(string: "http://127.0.0.1:\(api)/api/frame.jpeg?src=\(streamName)")! }
    }

    public static let streamName = "nest"
    /// The camera passed through FFmpeg (copy) for the app's live view.
    /// go2rtc keeps the codec header of the moment Nest connected (640x360), which
    /// breaks MSE playback once the picture switches to 1080p; FFmpeg rebuilds it
    /// from the current stream.
    public static let liveStreamName = "live"
    public static var apiPort: Int { Ports.agent.api }
    public static var rtspURL: String { Ports.agent.rtspURL }
    public static var webURL: URL { Ports.agent.webURL }
    public static var apiURL: URL { Ports.agent.apiURL }
    public static var snapshotURL: URL { Ports.agent.snapshotURL }

    /// go2rtc expands `${VAR}` from its environment, so the file holds no secrets.
    /// Every listener is bound to loopback; Nest itself is reached through
    /// outbound WebRTC, which does not need the WebRTC server port.
    public static func configText(ffmpegPath: String, ports: Ports = .agent) -> String {
        """
        streams:
          \(streamName): "nest:?client_id=${NEST_CLIENT_ID}&client_secret=${NEST_CLIENT_SECRET}&refresh_token=${NEST_REFRESH_TOKEN}&project_id=${NEST_PROJECT_ID}&device_id=${NEST_DEVICE_ID}"
          \(liveStreamName): "ffmpeg:\(ports.rtspURL)#video=copy"
        api:
          listen: "127.0.0.1:\(ports.api)"
        rtsp:
          listen: "127.0.0.1:\(ports.rtsp)"
        webrtc:
          listen: ""
        ffmpeg:
          bin: "\(ffmpegPath)"
        log:
          format: text
          time: ""

        """
    }

    public static func environment(for nest: NestreamConfig.Nest) -> [String: String] {
        [
            "NEST_CLIENT_ID": nest.clientID.trimmed,
            "NEST_CLIENT_SECRET": nest.clientSecret.trimmed,
            "NEST_REFRESH_TOKEN": nest.refreshToken.trimmed,
            "NEST_PROJECT_ID": nest.projectID.trimmed,
            "NEST_DEVICE_ID": nest.deviceID.trimmed,
        ]
    }

    static func responds(_ ports: Ports) async -> Bool {
        var request = URLRequest(url: ports.apiURL, timeoutInterval: 2)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let response = try? await URLSession.shared.data(for: request).1
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Pixel size of the camera's current keyframe, or `nil` if no frame is available yet.
    public static func frameSize(_ ports: Ports) async -> FrameSize? {
        var request = URLRequest(url: ports.snapshotURL, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return FrameSize(width: width, height: height)
    }
}

public struct FrameSize: Sendable, Equatable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var pixels: Int { width * height }
    public var description: String { "\(width)x\(height)" }
}

/// Nest starts every WebRTC session at a low resolution (640x360) and raises it
/// a few seconds later. FFmpeg in copy mode takes the stream header from the
/// first frames, so starting it too early makes YouTube ingest the low resolution.
public enum CameraWarmUp {
    public static let timeout: TimeInterval = 30
    public static let pollInterval: TimeInterval = 2
    /// Full HD, the highest resolution Nest cameras deliver over WebRTC.
    static let fullResolution = FrameSize(width: 1920, height: 1080)

    /// Whether the stream has reached its full resolution.
    /// - Parameters:
    ///   - first: The first frame seen since waiting started (`nil` for the first poll).
    ///   - best: The largest frame seen earlier in this run, for cameras below Full HD.
    public static func isFull(_ size: FrameSize) -> Bool {
        size.pixels >= fullResolution.pixels
    }

    public static func isReady(first: FrameSize?, current: FrameSize, best: FrameSize?) -> Bool {
        if isFull(current) { return true }
        if let best, current.pixels >= best.pixels { return true }
        if let first, current.pixels > first.pixels { return true }
        return false
    }
}
