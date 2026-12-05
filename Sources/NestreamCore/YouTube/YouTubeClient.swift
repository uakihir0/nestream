import Foundation

public struct YouTubeError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// General error with a user-facing message.
public struct NestreamError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct YouTubeStream: Codable, Equatable, Sendable {
    public let id: String
    public let streamName: String
    public let ingestionAddress: String

    public func outputURL(useRTMPS: Bool) -> String {
        if useRTMPS {
            return "rtmps://a.rtmps.youtube.com:443/live2/\(streamName)"
        }
        let base = ingestionAddress.hasSuffix("/") ? String(ingestionAddress.dropLast()) : ingestionAddress
        return "\(base)/\(streamName)"
    }
}

/// Broadcast life cycle values from the YouTube Live Streaming API.
public enum BroadcastLifecycle {
    public static let open: Set<String> = ["created", "ready", "testStarting", "liveStarting"]
    public static let streaming: Set<String> = ["live", "testing"]
    public static let finished: Set<String> = ["complete", "revoked"]
}

/// The subset of the YouTube Live Streaming API used by the supervisor.
public protocol YouTubeAPI: Sendable {
    func createStream(title: String) async throws -> YouTubeStream
    /// Returns `streamStatus` (e.g. `active`), or `nil` when the stream no longer exists.
    func streamStatus(id: String) async throws -> String?
    func createBroadcast(title: String, description: String, privacy: PrivacyStatus, scheduledStart: Date, scheduledEnd: Date) async throws -> String
    func bindBroadcast(id: String, streamID: String) async throws
    /// Returns `lifeCycleStatus`, or `nil` when the broadcast no longer exists.
    func broadcastLifecycle(id: String) async throws -> String?
    func transitionBroadcast(id: String, to status: String) async throws
    func deleteBroadcast(id: String) async throws
    /// Returns the ingest status and YouTube's health report, or `nil` when the stream no longer exists.
    func streamHealth(id: String) async throws -> StreamHealth?
    /// Sets the spoken language of the broadcast's video, which YouTube needs for automatic captions.
    func setVideoLanguage(id: String, language: String) async throws
}

extension YouTubeAPI {
    public func streamHealth(id: String) async throws -> StreamHealth? { nil }
    public func setVideoLanguage(id: String, language: String) async throws {}
}

/// What YouTube reports about the ingested video (`liveStreams.status`).
public struct StreamHealth: Equatable, Sendable {
    public var streamStatus: String
    /// `good`, `ok`, `bad` or `noData`.
    public var health: String?
    /// `configurationIssues[].type`, e.g. `videoIngestionFasterThanRealtime`.
    public var issues: [String]

    public init(streamStatus: String, health: String?, issues: [String]) {
        self.streamStatus = streamStatus
        self.health = health
        self.issues = issues
    }

    /// Issues that mean YouTube is not using the video, so FFmpeg should reconnect.
    static let fatalIssues: Set<String> = ["videoIngestionFasterThanRealtime"]

    public var needsReconnect: Bool {
        streamStatus != "active" || !Self.fatalIssues.isDisjoint(with: issues)
    }
}

public actor YouTubeClient: YouTubeAPI {
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let apiRoot = URL(string: "https://www.googleapis.com/youtube/v3/")!

    private let clientID: String
    private let clientSecret: String
    private let refreshToken: String
    private let session: URLSession
    private var accessToken = ""
    private var tokenExpiry = Date.distantPast

    public init(clientID: String, clientSecret: String, refreshToken: String, session: URLSession = .shared) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.refreshToken = refreshToken
        self.session = session
    }

    // MARK: - API

    public func createStream(title: String) async throws -> YouTubeStream {
        let payload = try await request(
            "POST", "liveStreams",
            query: ["part": "snippet,cdn,contentDetails"],
            body: [
                "snippet": ["title": String(title.prefix(128))],
                "cdn": ["ingestionType": "rtmp", "resolution": "variable", "frameRate": "variable"],
                "contentDetails": ["isReusable": true],
            ]
        )
        guard let id = payload["id"] as? String,
              let cdn = payload["cdn"] as? [String: Any],
              let ingestion = cdn["ingestionInfo"] as? [String: Any],
              let name = ingestion["streamName"] as? String,
              let address = ingestion["ingestionAddress"] as? String
        else { throw YouTubeError("YouTube returned an unexpected liveStream response") }
        return YouTubeStream(id: id, streamName: name, ingestionAddress: address)
    }

    public func streamStatus(id: String) async throws -> String? {
        let item = try await firstItem("liveStreams", query: ["part": "status", "id": id])
        guard let item else { return nil }
        return (item["status"] as? [String: Any])?["streamStatus"] as? String ?? ""
    }

    public func streamHealth(id: String) async throws -> StreamHealth? {
        let item = try await firstItem("liveStreams", query: ["part": "status", "id": id])
        guard let status = item?["status"] as? [String: Any] else { return nil }
        let health = status["healthStatus"] as? [String: Any]
        let issues = (health?["configurationIssues"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        return StreamHealth(
            streamStatus: status["streamStatus"] as? String ?? "",
            health: health?["status"] as? String,
            issues: issues
        )
    }

    public func createBroadcast(
        title: String, description: String, privacy: PrivacyStatus, scheduledStart: Date, scheduledEnd: Date
    ) async throws -> String {
        let formatter = ISO8601DateFormatter()
        let payload = try await request(
            "POST", "liveBroadcasts",
            query: ["part": "snippet,status,contentDetails"],
            body: [
                "snippet": [
                    "title": String(title.prefix(100)),
                    "description": description,
                    "scheduledStartTime": formatter.string(from: scheduledStart),
                    "scheduledEndTime": formatter.string(from: scheduledEnd),
                ],
                "status": ["privacyStatus": privacy.rawValue, "selfDeclaredMadeForKids": false],
                "contentDetails": [
                    "enableAutoStart": false,
                    "enableAutoStop": false,
                    "enableDvr": true,
                    "recordFromStart": true,
                    "latencyPreference": "normal",
                    "projection": "rectangular",
                    "monitorStream": ["enableMonitorStream": false],
                ],
            ]
        )
        guard let id = payload["id"] as? String else {
            throw YouTubeError("YouTube returned an unexpected liveBroadcast response")
        }
        return id
    }

    public func setVideoLanguage(id: String, language: String) async throws {
        // videos.update は snippet を丸ごと置き換えるので、今の内容を読んでから言語だけ変える。
        guard let item = try await firstItem("videos", query: ["part": "snippet", "id": id]),
              let current = item["snippet"] as? [String: Any]
        else {
            throw YouTubeError("YouTube の動画 \(id) が見つかりません")
        }
        var snippet: [String: Any] = [
            "title": current["title"] as? String ?? "",
            "description": current["description"] as? String ?? "",
            "categoryId": current["categoryId"] as? String ?? "22",
            "defaultLanguage": language,
            "defaultAudioLanguage": language,
        ]
        if let tags = current["tags"] {
            snippet["tags"] = tags
        }
        _ = try await request("PUT", "videos", query: ["part": "snippet"], body: ["id": id, "snippet": snippet])
    }

    public func bindBroadcast(id: String, streamID: String) async throws {
        _ = try await request(
            "POST", "liveBroadcasts/bind",
            query: ["part": "id,contentDetails", "id": id, "streamId": streamID]
        )
    }

    public func broadcastLifecycle(id: String) async throws -> String? {
        let item = try await firstItem("liveBroadcasts", query: ["part": "status", "id": id])
        guard let item else { return nil }
        return (item["status"] as? [String: Any])?["lifeCycleStatus"] as? String ?? ""
    }

    public func transitionBroadcast(id: String, to status: String) async throws {
        _ = try await request(
            "POST", "liveBroadcasts/transition",
            query: ["part": "id,status", "id": id, "broadcastStatus": status]
        )
    }

    public func deleteBroadcast(id: String) async throws {
        _ = try await request("DELETE", "liveBroadcasts", query: ["id": id])
    }

    // MARK: - Transport

    private func firstItem(_ resource: String, query: [String: String]) async throws -> [String: Any]? {
        let payload = try await request("GET", resource, query: query)
        return (payload["items"] as? [[String: Any]])?.first
    }

    private func request(
        _ method: String,
        _ resource: String,
        query: [String: String],
        body: [String: Any]? = nil,
        attempts: Int = 5
    ) async throws -> [String: Any] {
        if Date() >= tokenExpiry.addingTimeInterval(-60) {
            try await refreshAccessToken()
        }
        var components = URLComponents(url: Self.apiRoot.appendingPathComponent(resource), resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) }

        for attempt in 0..<attempts {
            var request = URLRequest(url: components.url!, timeoutInterval: 30)
            request.httpMethod = method
            request.httpBody = bodyData
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let isLast = attempt + 1 == attempts
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if isLast { throw YouTubeError("YouTube API connection failed: \(error.localizedDescription)") }
                try await backoff(attempt)
                continue
            }

            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                guard !data.isEmpty else { return [:] }
                return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
            if status == 401, attempt == 0 {
                try await refreshAccessToken()
                continue
            }
            if [429, 500, 502, 503, 504].contains(status), !isLast {
                try await backoff(attempt)
                continue
            }
            throw YouTubeError("YouTube API \(method) \(resource) failed (\(status)): \(Self.describe(data))")
        }
        throw YouTubeError("YouTube API request exhausted retries")
    }

    private func refreshAccessToken() async throws {
        var request = URLRequest(url: Self.tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormEncoding.encode([
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw YouTubeError("OAuth token refresh failed: \(error.localizedDescription)")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = payload["access_token"] as? String
        else { throw YouTubeError("OAuth token refresh failed: \(Self.describe(data))") }
        accessToken = token
        tokenExpiry = Date().addingTimeInterval((payload["expires_in"] as? Double) ?? 3600)
    }

    private func backoff(_ attempt: Int) async throws {
        try await Task.sleep(for: .seconds(min(pow(2, Double(attempt)), 20)))
    }

    /// Extracts Google's error message without dumping the whole JSON body.
    static func describe(_ data: Data) -> String {
        if let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = payload["error"] as? [String: Any], let message = error["message"] as? String {
                return message
            }
            if let error = payload["error"] as? String {
                return [error, payload["error_description"] as? String].compactMap(\.self).joined(separator: ": ")
            }
        }
        return String(decoding: data.prefix(500), as: UTF8.self)
    }
}

enum FormEncoding {
    static func encode(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            .joined(separator: "&")
            .data(using: .utf8)!
    }
}
