import NestreamCore
import SwiftUI

/// What the user should understand at a glance, combining launchd and the agent's report.
enum OverallState: Equatable {
    case stopped
    case starting(String)
    case waitingIngest
    case live
    case rotating
    case recovering(String?)
    case needsAttention(String?)
    case notResponding

    init(agent: LaunchAgent.State, status: AgentStatus?) {
        switch agent {
        case .notInstalled:
            self = .stopped
        case .waiting:
            self = .recovering(status?.lastError)
        case .running(let pid):
            guard let status, status.pid == pid else {
                self = .starting("エージェントを起動しています")
                return
            }
            if status.isStale() {
                self = .notResponding
                return
            }
            switch status.phase {
            case .starting, .waitingCamera, .preparing, .stopped, .unknown:
                self = .starting(status.message)
            case .waitingIngest: self = .waitingIngest
            case .live: self = .live
            case .rotating: self = .rotating
            case .retrying: self = .recovering(status.lastError)
            case .invalidConfig: self = .needsAttention(status.lastError)
            }
        }
    }

    var isActive: Bool { self != .stopped }

    var title: String {
        switch self {
        case .stopped: "停止中"
        case .starting: "準備中"
        case .waitingIngest: "YouTube の受信待ち"
        case .live: "配信中"
        case .rotating: "アーカイブを切替中"
        case .recovering: "復旧中"
        case .needsAttention: "設定の確認が必要です"
        case .notResponding: "応答がありません"
        }
    }

    var detail: String {
        switch self {
        case .stopped: "開始すると、アプリを閉じても配信を続けます。"
        case .starting(let message): message
        case .waitingIngest: "FFmpeg から YouTube へ送信を始めています。通常 1 分ほどで配信が始まります。"
        case .live: "YouTube Live へ配信しています。"
        case .rotating: "現在の枠を確定し、次のアーカイブ枠を作成しています。"
        case .recovering: "問題が起きたため、自動で再試行しています。"
        case .needsAttention: "設定を見直して保存し、再起動してください。"
        case .notResponding: "エージェントから状態が届いていません。ログを確認してください。"
        }
    }

    var symbol: String {
        switch self {
        case .stopped: "pause.circle.fill"
        case .starting, .rotating: "arrow.triangle.2.circlepath.circle.fill"
        case .waitingIngest: "antenna.radiowaves.left.and.right.circle.fill"
        case .live: "dot.radiowaves.left.and.right"
        case .recovering: "exclamationmark.arrow.triangle.2.circlepath"
        case .needsAttention, .notResponding: "exclamationmark.triangle.fill"
        }
    }

    var menuBarSymbol: String {
        switch self {
        case .stopped: "video.slash"
        case .live: "video.fill"
        case .needsAttention, .notResponding, .recovering: "exclamationmark.triangle"
        default: "video"
        }
    }

    var color: Color {
        switch self {
        case .stopped: .secondary
        case .starting, .rotating, .waitingIngest: .blue
        case .live: .red
        case .recovering: .orange
        case .needsAttention, .notResponding: .yellow
        }
    }

}
