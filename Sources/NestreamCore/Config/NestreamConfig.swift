import Foundation

public enum PrivacyStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case unlisted
    case `private`
    case `public`

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .unlisted: "限定公開"
        case .private: "非公開"
        case .public: "公開"
        }
    }
}

/// Spoken languages offered for a broadcast's video (YouTube language codes).
/// YouTube uses the language to generate automatic captions; whether captions
/// are actually available depends on YouTube.
public enum AudioLanguage {
    public struct Option: Identifiable, Hashable, Sendable {
        public let code: String
        public let name: String
        public var id: String { code }
    }

    public static let options: [Option] = [
        ("ja", "日本語"), ("en", "英語"), ("ko", "韓国語"),
        ("zh-CN", "中国語（簡体字）"), ("zh-TW", "中国語（繁体字）"),
        ("es", "スペイン語"), ("fr", "フランス語"), ("de", "ドイツ語"), ("it", "イタリア語"),
        ("pt", "ポルトガル語"), ("ru", "ロシア語"), ("nl", "オランダ語"), ("tr", "トルコ語"),
        ("uk", "ウクライナ語"), ("vi", "ベトナム語"), ("id", "インドネシア語"), ("th", "タイ語"),
        ("hi", "ヒンディー語"), ("ar", "アラビア語"),
    ].map { Option(code: $0.0, name: $0.1) }

    /// Display name for a code, including codes not in `options` (e.g. from an imported file).
    public static func name(for code: String) -> String {
        if code.isEmpty { return "指定しない" }
        return options.first { $0.code == code }?.name ?? code
    }
}

public enum VideoMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case copy
    case transcode

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .copy: "そのまま送信（低負荷）"
        case .transcode: "再エンコード"
        }
    }

    public var shortLabel: String {
        switch self {
        case .copy: "H.264 コピー"
        case .transcode: "H.264 再エンコード"
        }
    }
}

/// Everything the agent needs to run. Stored as JSON with 0600 permissions.
///
/// Every field has a default so that older files keep decoding after new
/// settings are added.
public struct NestreamConfig: Codable, Equatable, Sendable {
    public struct Nest: Codable, Equatable, Sendable {
        public var clientID = ""
        public var clientSecret = ""
        public var refreshToken = ""
        public var projectID = ""
        public var deviceID = ""

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            clientID = try c.value(.clientID, default: "")
            clientSecret = try c.value(.clientSecret, default: "")
            refreshToken = try c.value(.refreshToken, default: "")
            projectID = try c.value(.projectID, default: "")
            deviceID = try c.value(.deviceID, default: "")
        }
    }

    public struct YouTube: Codable, Equatable, Sendable {
        public static let defaultTitleTemplate = "Nest Cam {start:%Y-%m-%d %H:%M} - {end:%H:%M}"
        public static let defaultDescription = "Automatically archived Nest Cam stream."

        public var clientID = ""
        public var clientSecret = ""
        public var refreshToken = ""
        public var privacy = PrivacyStatus.unlisted
        public var titleTemplate = defaultTitleTemplate
        public var description = defaultDescription
        /// 動画の音声の言語 (BCP-47)。YouTube が自動字幕を作るのに使う。空なら設定しない。
        public var audioLanguage = "ja"

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            clientID = try c.value(.clientID, default: "")
            clientSecret = try c.value(.clientSecret, default: "")
            refreshToken = try c.value(.refreshToken, default: "")
            privacy = try c.value(.privacy, default: .unlisted)
            titleTemplate = try c.value(.titleTemplate, default: Self.defaultTitleTemplate)
            description = try c.value(.description, default: Self.defaultDescription)
            audioLanguage = try c.value(.audioLanguage, default: "ja")
        }
    }

    public struct Video: Codable, Equatable, Sendable {
        public var mode = VideoMode.copy
        public var videoBitrate = "4000k"
        public var audioBitrate = "128k"

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            mode = try c.value(.mode, default: .copy)
            videoBitrate = try c.value(.videoBitrate, default: "4000k")
            audioBitrate = try c.value(.audioBitrate, default: "128k")
        }
    }

    public struct Advanced: Codable, Equatable, Sendable {
        public var timeZone = "Asia/Tokyo"
        public var useRTMPS = true
        /// 空なら Homebrew などの既定の場所から探す。
        public var ffmpegPath = ""
        public var restartDelay: Double = 5
        public var activeTimeout: Double = 180
        /// 配信中は Mac のアイドルスリープを抑止する。
        public var preventSleep = true

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timeZone = try c.value(.timeZone, default: "Asia/Tokyo")
            useRTMPS = try c.value(.useRTMPS, default: true)
            ffmpegPath = try c.value(.ffmpegPath, default: "")
            restartDelay = try c.value(.restartDelay, default: 5)
            activeTimeout = try c.value(.activeTimeout, default: 180)
            preventSleep = try c.value(.preventSleep, default: true)
        }
    }

    public struct Notifications: Codable, Equatable, Sendable {
        /// 空なら通知しない。
        public var discordWebhookURL = ""

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            discordWebhookURL = try c.value(.discordWebhookURL, default: "")
        }

        public var isDiscordEnabled: Bool { discordWebhookURL.isFilled }

        /// Why the Webhook URL cannot be used, or `nil` when it is empty or valid.
        public var discordWebhookProblem: String? {
            isDiscordEnabled ? DiscordWebhook.validate(discordWebhookURL) : nil
        }
    }

    public var nest = Nest()
    public var youtube = YouTube()
    public var video = Video()
    public var advanced = Advanced()
    public var notifications = Notifications()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nest = try c.value(.nest, default: Nest())
        youtube = try c.value(.youtube, default: YouTube())
        video = try c.value(.video, default: Video())
        advanced = try c.value(.advanced, default: Advanced())
        notifications = try c.value(.notifications, default: Notifications())
    }

    // MARK: - Validation

    public var isNestConfigured: Bool {
        [nest.clientID, nest.clientSecret, nest.refreshToken, nest.projectID, nest.deviceID]
            .allSatisfy(\.isFilled)
    }

    public var hasYouTubeClient: Bool {
        youtube.clientID.isFilled && youtube.clientSecret.isFilled
    }

    public var isYouTubeAuthorized: Bool {
        hasYouTubeClient && youtube.refreshToken.isFilled
    }

    public var timeZoneValue: TimeZone? {
        TimeZone(identifier: advanced.timeZone)
    }

    /// Labels of required fields that are still empty.
    public var missingFields: [String] {
        [
            ("Nest Client ID", nest.clientID),
            ("Nest Client Secret", nest.clientSecret),
            ("Nest Refresh Token", nest.refreshToken),
            ("Nest Project ID", nest.projectID),
            ("Nest Device ID", nest.deviceID),
            ("YouTube Client ID", youtube.clientID),
            ("YouTube Client Secret", youtube.clientSecret),
            ("YouTube Refresh Token", youtube.refreshToken),
        ].filter { !$0.1.isFilled }.map(\.0)
    }

    /// Human-readable problems that prevent the agent from streaming.
    public func problems() -> [String] {
        var problems: [String] = []
        let missing = missingFields
        if !missing.isEmpty {
            problems.append("未入力: " + missing.joined(separator: ", "))
        }
        if timeZoneValue == nil {
            problems.append("タイムゾーン \(advanced.timeZone) を認識できません")
        }
        if video.mode == .transcode, !Bitrate.isValid(video.videoBitrate) {
            problems.append("映像ビットレートは 4000k や 6M の形式で入力してください")
        }
        if !Bitrate.isValid(video.audioBitrate) {
            problems.append("音声ビットレートは 128k の形式で入力してください")
        }
        if let error = TitleTemplate.validate(youtube.titleTemplate) {
            problems.append(error)
        }
        if let error = notifications.discordWebhookProblem {
            problems.append(error)
        }
        return problems
    }
}

extension String {
    var isFilled: Bool {
        !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}
