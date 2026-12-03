import SwiftUI

enum SidebarPage: String, CaseIterable, Identifiable {
    case dashboard
    case logs
    case nest
    case youtube
    case broadcast
    case advanced

    static let monitoring: [SidebarPage] = [.dashboard, .logs]
    static let settings: [SidebarPage] = [.nest, .youtube, .broadcast, .advanced]

    var id: String { rawValue }

    var isSettings: Bool { Self.settings.contains(self) }

    var title: String {
        switch self {
        case .dashboard: "運用"
        case .logs: "ログ"
        case .nest: "Nest カメラ"
        case .youtube: "YouTube"
        case .broadcast: "配信と映像"
        case .advanced: "詳細"
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "dot.radiowaves.left.and.right"
        case .logs: "text.alignleft"
        case .nest: "web.camera.fill"
        case .youtube: "play.rectangle.fill"
        case .broadcast: "film.stack.fill"
        case .advanced: "gearshape.fill"
        }
    }

    var color: Color {
        switch self {
        case .dashboard: .blue
        case .logs: .gray
        case .nest: .teal
        case .youtube: .red
        case .broadcast: .purple
        case .advanced: .gray
        }
    }
}

/// White symbol on a coloured rounded square, like System Settings.
struct SidebarIcon: View {
    let page: SidebarPage

    var body: some View {
        Image(systemName: page.symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(page.color.gradient, in: .rect(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
    }
}
