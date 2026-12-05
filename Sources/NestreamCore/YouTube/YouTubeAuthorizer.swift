import CryptoKit
import Foundation
import Network

/// OAuth 2.0 for installed apps: opens the browser, receives the redirect on a
/// loopback port and exchanges the code (with PKCE) for a refresh token.
public struct YouTubeAuthorizer: Sendable {
    static let scope = "https://www.googleapis.com/auth/youtube.force-ssl"
    static let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!

    public let clientID: String
    public let clientSecret: String
    public var timeout: Duration = .seconds(300)

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmed
        self.clientSecret = clientSecret.trimmed
    }

    /// Returns a refresh token. `openURL` is called with the consent page URL.
    public func authorize(openURL: @Sendable (URL) -> Void) async throws -> String {
        let state = Self.randomToken()
        let server = LoopbackServer(expectedState: state)
        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let verifier = Self.randomToken() + Self.randomToken()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded

        var components = URLComponents(url: Self.authURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        openURL(components.url!)

        let query = try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: [String: String].self) { group in
                group.addTask { try await server.waitForCallback() }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw YouTubeError("Google 認証がタイムアウトしました")
                }
                defer { group.cancelAll(); server.stop() }
                return try await group.next()!
            }
        } onCancel: {
            server.stop()
        }

        if let error = query["error"] {
            throw YouTubeError("Google 認証が拒否されました (\(error))")
        }
        guard let code = query["code"] else {
            throw YouTubeError("認可コードを受け取れませんでした")
        }
        return try await exchange(code: code, redirectURI: redirectURI, verifier: verifier)
    }

    private func exchange(code: String, redirectURI: String, verifier: String) async throws -> String {
        var request = URLRequest(url: YouTubeClient.tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormEncoding.encode([
            "client_id": clientID,
            "client_secret": clientSecret,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw YouTubeError("トークンの取得に失敗しました: \(YouTubeClient.describe(data))")
        }
        let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let refreshToken = payload?["refresh_token"] as? String else {
            throw YouTubeError(
                "Refresh Token が返されませんでした。Google アカウントのアプリ連携を解除してから再度お試しください。"
            )
        }
        return refreshToken
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncoded
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Single-purpose HTTP listener on 127.0.0.1 that captures one OAuth redirect.
final class LoopbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "nestream.oauth.loopback")
    private var listener: NWListener?
    private var callback: CheckedContinuation<[String: String], Error>?
    private var pending: Result<[String: String], Error>?
    private let expectedState: String

    init(expectedState: String) {
        self.expectedState = expectedState
    }

    /// Starts listening on an ephemeral port and returns it.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        // 状態の通知は複数回来るので、最初の 1 回だけ continuation を再開する。
        @Sendable func claimFirst(_ done: inout Bool) -> Bool {
            let first = !done
            done = true
            return first
        }
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = Locked(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.withLock({ claimFirst(&$0) }) {
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if resumed.withLock({ claimFirst(&$0) }) {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let pending = self.pending {
                    continuation.resume(with: pending)
                } else {
                    self.callback = continuation
                }
            }
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<[String: String], Error>) {
        if let callback {
            self.callback = nil
            callback.resume(with: result)
        } else if pending == nil {
            pending = result
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let query = Self.query(fromRequest: request)
            let matches = query["state"] == self.expectedState && !self.expectedState.isEmpty
            let ok = matches && query["code"] != nil
            let message = !matches
                ? "OAuth の state が一致しません。"
                : ok ? "認証が完了しました。このタブを閉じて Nestream に戻ってください。"
                     : "認証が完了しませんでした。Nestream に戻ってやり直してください。"
            Self.reply(connection, status: ok ? 200 : 400, message: message)
            if matches {
                self.finish(.success(query))
            }
        }
    }

    static func query(fromRequest request: String) -> [String: String] {
        // "GET /callback?code=...&state=... HTTP/1.1"
        guard let line = request.split(separator: "\r\n").first else { return [:] }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: String(parts[1])) else { return [:] }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private static func reply(_ connection: NWConnection, status: Int, message: String) {
        let body = """
            <!doctype html><html lang="ja"><meta charset="utf-8"><title>Nestream</title>
            <body style="font: 16px -apple-system, sans-serif; margin: 4em; color: #333">
            <h2>Nestream</h2><p>\(message)</p></body></html>
            """
        let data = Data(body.utf8)
        let header = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Bad Request")\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
