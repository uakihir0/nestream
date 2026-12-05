import Foundation

/// How the dashboard shows the camera.
enum PreviewMode: String, CaseIterable, Identifiable {
    /// Live video played from go2rtc (MSE, hardware decoded).
    case live
    case everySecond
    case everyFiveSeconds

    var id: Self { self }

    var label: String {
        switch self {
        case .live: "リアルタイム"
        case .everySecond: "1 秒ごと"
        case .everyFiveSeconds: "5 秒ごと"
        }
    }

    /// Seconds between still frames, or `nil` for live video.
    var interval: TimeInterval? {
        switch self {
        case .live: nil
        case .everySecond: 1
        case .everyFiveSeconds: 5
        }
    }

    static let defaultsKey = "previewMode"

    static var saved: PreviewMode {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(PreviewMode.init(rawValue:)) ?? .live
    }
}
