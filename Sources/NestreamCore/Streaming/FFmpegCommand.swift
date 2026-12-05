import Foundation

public enum Bitrate {
    public static func isValid(_ value: String) -> Bool {
        value.trimmed.wholeMatch(of: /\d+[kKmM]?/) != nil
    }

    /// `4000k` -> `8000k`. Used for the encoder buffer size.
    public static func doubled(_ value: String) -> String {
        let value = value.trimmed
        guard let last = value.last else { return value }
        if "kKmM".contains(last), let number = Int(value.dropLast()) {
            return "\(number * 2)\(last)"
        }
        return Int(value).map { String($0 * 2) } ?? value
    }
}

public enum FFmpegCommand {
    /// Reads the camera from go2rtc's RTSP.
    ///
    /// Timestamps are taken from the arrival time instead of the stream: when go2rtc
    /// renews the Nest WebRTC session, the RTP timestamps jump (by hours), and passing
    /// that on makes YouTube reject the video as "faster than realtime".
    static func inputArguments(_ input: String) -> [String] {
        [
            "-use_wallclock_as_timestamps", "1",
            "-rtsp_transport", "tcp",
            "-timeout", "15000000", // RTSP のソケット I/O タイムアウト (マイクロ秒)
            "-i", input,
        ]
    }

    /// Reads the camera and discards it. As long as one consumer stays connected,
    /// go2rtc keeps the Nest session, so it stays at full resolution while the
    /// streaming FFmpeg is restarted (for example at every archive rotation).
    public static func keepAliveArguments(input: String) -> [String] {
        [
            "-hide_banner",
            "-loglevel", "error",
            "-nostdin",
        ] + inputArguments(input) + [
            "-map", "0:v:0",
            "-c", "copy",
            "-f", "null",
            "-",
        ]
    }

    /// Decodes the camera and overwrites `output` with a JPEG every `interval` seconds.
    /// For intervals of 2 seconds or more only keyframes (every 2 seconds) are decoded.
    /// `size` fixes the output: FFmpeg would otherwise keep the size of the first frame,
    /// which is 640x360 whenever the Nest session has just started.
    public static func frameArguments(input: String, interval: TimeInterval, size: FrameSize, output: String) -> [String] {
        var arguments = [
            "-hide_banner",
            // 接続直後はキーフレームが届くまでデコードエラーが続くので、致命的なものだけ記録する。
            "-loglevel", "fatal",
            "-nostdin",
        ]
        if interval >= 2 {
            arguments += ["-skip_frame", "nokey"]
        }
        arguments += inputArguments(input) + [
            "-an",
            "-vf", "fps=1/\(Int(interval.rounded())),scale=\(size.width):\(size.height)",
            "-q:v", "3",
            "-update", "1",
            "-atomic_writing", "1",
            "-y", output,
        ]
        return arguments
    }

    public static func arguments(input: String, output: String, video: NestreamConfig.Video) -> [String] {
        var arguments = [
            "-hide_banner",
            "-loglevel", "warning",
            "-nostdin",
        ] + inputArguments(input) + [
            "-map", "0:v:0",
            "-map", "0:a:0?",
        ]
        switch video.mode {
        case .copy:
            arguments += ["-c:v", "copy"]
        case .transcode:
            let bitrate = video.videoBitrate.trimmed
            arguments += [
                "-c:v", "libx264",
                "-preset", "veryfast",
                "-b:v", bitrate,
                "-maxrate", bitrate,
                "-bufsize", Bitrate.doubled(bitrate),
                // YouTube 推奨の 2 秒キーフレーム間隔 (30fps 前提)。
                "-g", "60",
                "-keyint_min", "60",
                "-sc_threshold", "0",
            ]
        }
        arguments += [
            "-c:a", "aac",
            "-b:a", video.audioBitrate.trimmed,
            "-ar", "48000",
            // 到着時刻のタイムスタンプは揺らぐので、音声は欠けや重なりを埋めて映像とそろえる。
            "-af", "aresample=async=1",
            "-flvflags", "no_duration_filesize",
            "-f", "flv",
            output,
        ]
        return arguments
    }
}
