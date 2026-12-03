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
    public static func arguments(input: String, output: String, video: NestreamConfig.Video) -> [String] {
        var arguments = [
            "-hide_banner",
            "-loglevel", "warning",
            "-nostdin",
            "-rtsp_transport", "tcp",
            "-rw_timeout", "15000000",
            "-i", input,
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
            "-flvflags", "no_duration_filesize",
            "-f", "flv",
            output,
        ]
        return arguments
    }
}
