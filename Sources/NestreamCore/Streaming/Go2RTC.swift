import Foundation

/// Configuration for the bundled go2rtc, which turns the Nest WebRTC feed into local RTSP.
public enum Go2RTC {
    public static let apiPort = 1984
    public static let rtspPort = 8554
    public static let streamName = "nest"
    public static var rtspURL: String { "rtsp://127.0.0.1:\(rtspPort)/\(streamName)" }
    public static var webURL: URL { URL(string: "http://127.0.0.1:\(apiPort)/")! }
    public static var apiURL: URL { URL(string: "http://127.0.0.1:\(apiPort)/api")! }
    /// JPEG snapshot of the camera (go2rtc decodes a keyframe with FFmpeg).
    public static var snapshotURL: URL { URL(string: "http://127.0.0.1:\(apiPort)/api/frame.jpeg?src=\(streamName)")! }

    /// go2rtc expands `${VAR}` from its environment, so the file holds no secrets.
    /// Every listener is bound to loopback; Nest itself is reached through
    /// outbound WebRTC, which does not need the WebRTC server port.
    public static func configText(ffmpegPath: String) -> String {
        """
        streams:
          \(streamName): "nest:?client_id=${NEST_CLIENT_ID}&client_secret=${NEST_CLIENT_SECRET}&refresh_token=${NEST_REFRESH_TOKEN}&project_id=${NEST_PROJECT_ID}&device_id=${NEST_DEVICE_ID}"
        api:
          listen: "127.0.0.1:\(apiPort)"
        rtsp:
          listen: "127.0.0.1:\(rtspPort)"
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
}
