import Foundation

public enum ConfigStore {
    /// Loads `config.json`, migrating the old Docker `.env` on first run.
    public static func load(paths: AppPaths = .standard) throws -> NestreamConfig {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: paths.configFile.path) {
            let data = try Data(contentsOf: paths.configFile)
            return try JSONDecoder().decode(NestreamConfig.self, from: data)
        }
        if let text = try? String(contentsOf: paths.legacyEnvironmentFile, encoding: .utf8) {
            let config = NestreamConfig(environment: DotEnv.parse(text))
            try save(config, paths: paths)
            return config
        }
        return NestreamConfig()
    }

    public static func save(_ config: NestreamConfig, paths: AppPaths = .standard) throws {
        try paths.createDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.writePrivateFile(try encoder.encode(config), to: paths.configFile)
    }
}

extension NestreamConfig {
    /// Builds a configuration from the variables used by the former Docker setup.
    public init(environment env: [String: String]) {
        self.init()
        func value(_ key: String) -> String? {
            guard let raw = env[key]?.trimmed, !raw.isEmpty else { return nil }
            return raw
        }
        nest.clientID = value("NEST_CLIENT_ID") ?? ""
        nest.clientSecret = value("NEST_CLIENT_SECRET") ?? ""
        nest.refreshToken = value("NEST_REFRESH_TOKEN") ?? ""
        nest.projectID = value("NEST_PROJECT_ID") ?? ""
        nest.deviceID = value("NEST_DEVICE_ID") ?? ""
        youtube.clientID = value("YOUTUBE_CLIENT_ID") ?? ""
        youtube.clientSecret = value("YOUTUBE_CLIENT_SECRET") ?? ""
        youtube.refreshToken = value("YOUTUBE_REFRESH_TOKEN") ?? ""
        if let privacy = value("YOUTUBE_PRIVACY_STATUS").flatMap(PrivacyStatus.init(rawValue:)) {
            youtube.privacy = privacy
        }
        if let template = value("YOUTUBE_TITLE_TEMPLATE") {
            youtube.titleTemplate = template
        }
        if let description = env["YOUTUBE_DESCRIPTION"] {
            youtube.description = description
        }
        if let mode = value("VIDEO_MODE").flatMap(VideoMode.init(rawValue:)) {
            video.mode = mode
        }
        video.videoBitrate = value("VIDEO_BITRATE") ?? video.videoBitrate
        video.audioBitrate = value("AUDIO_BITRATE") ?? video.audioBitrate
        advanced.timeZone = value("TZ") ?? advanced.timeZone
        if let rtmps = value("YOUTUBE_USE_RTMPS") {
            advanced.useRTMPS = ["1", "true", "yes", "on"].contains(rtmps.lowercased())
        }
        advanced.restartDelay = value("FFMPEG_RESTART_DELAY").flatMap(Double.init) ?? advanced.restartDelay
        advanced.activeTimeout = value("YOUTUBE_ACTIVE_TIMEOUT").flatMap(Double.init) ?? advanced.activeTimeout
    }
}

/// Parser for the `.env` files written by earlier versions of the app.
public enum DotEnv {
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: separator)...])
            if value.count >= 2, value.first == "\"", value.last == "\"" {
                value = unescape(String(value.dropFirst().dropLast()))
            } else if value.count >= 2, value.first == "'", value.last == "'" {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    private static func unescape(_ value: String) -> String {
        var output = ""
        var iterator = value.makeIterator()
        while let character = iterator.next() {
            guard character == "\\", let next = iterator.next() else {
                output.append(character)
                continue
            }
            output.append(next == "n" ? "\n" : next)
        }
        return output
    }
}
