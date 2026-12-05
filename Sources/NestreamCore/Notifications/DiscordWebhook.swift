import Foundation

/// Posts messages to a Discord channel through an incoming webhook.
public struct DiscordWebhook: Sendable {
    public let url: URL

    /// Accepts `https://discord.com/api/webhooks/<id>/<token>` (also discordapp.com, ptb. and canary.).
    public init?(_ string: String) {
        guard DiscordWebhook.validate(string) == nil, let url = URL(string: string.trimmed) else { return nil }
        self.url = url
    }

    /// Returns a message when `string` is not a Discord webhook URL.
    public static func validate(_ string: String) -> String? {
        let text = string.trimmed
        guard let components = URLComponents(string: text),
              components.scheme == "https",
              let host = components.host?.lowercased(),
              ["discord.com", "discordapp.com", "ptb.discord.com", "canary.discord.com"].contains(host)
        else {
            return "Discord の Webhook URL（https://discord.com/api/webhooks/…）を入力してください"
        }
        let parts = components.path.split(separator: "/")
        guard parts.count >= 4, parts[0] == "api", parts[1] == "webhooks", parts[2].allSatisfy(\.isNumber) else {
            return "Discord の Webhook URL（https://discord.com/api/webhooks/…）を入力してください"
        }
        return nil
    }

    /// Sends `content` as "Nestream". Retries once when Discord asks to slow down.
    public func post(_ content: String, session: URLSession = .shared) async throws {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": "Nestream",
            "content": String(content.prefix(2000)),
            // 配信タイトルに @everyone などが含まれていても通知を飛ばさない。
            "allowed_mentions": ["parse": [String]()],
        ])

        for attempt in 1...2 {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return }
            if status == 429, attempt == 1 {
                let wait = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["retry_after"] as? Double ?? 2
                try await Task.sleep(for: .seconds(min(max(wait, 0.5), 30)))
                continue
            }
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw NestreamError("Discord への投稿に失敗しました（HTTP \(status)\(detail.map { ": \($0)" } ?? "")）")
        }
    }
}

/// The message posted when a new broadcast (and therefore a new URL) goes live.
public enum BroadcastNotice {
    public static func liveMessage(
        title: String, broadcastID: String, start: Date, end: Date, timeZone: TimeZone, privacy: PrivacyStatus
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.timeZone = timeZone
        formatter.dateFormat = "M/d H:mm"
        let endFormatter = DateFormatter()
        endFormatter.locale = formatter.locale
        endFormatter.timeZone = timeZone
        endFormatter.dateFormat = "H:mm"
        var lines = [
            "🔴 **配信を開始しました**（\(formatter.string(from: start)) – \(endFormatter.string(from: end))）",
            title,
            "https://www.youtube.com/watch?v=\(broadcastID)",
        ]
        if privacy == .private {
            lines.append("※ 非公開のため、チャンネルの所有者だけが視聴できます")
        }
        return lines.joined(separator: "\n")
    }

    public static let testMessage = "✅ Nestream からのテスト投稿です。配信の URL が変わるとこのチャンネルに通知します。"
}
