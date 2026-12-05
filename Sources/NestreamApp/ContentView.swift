import NestreamCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            Group {
                switch model.selection ?? .dashboard {
                case .dashboard: DashboardView()
                case .logs: LogsView()
                case let page: SettingsView(page: page)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label("状態を更新", systemImage: "arrow.clockwise")
                    }
                    .help("状態を更新 (⌘R)")
                }
            }
        }
        // 設定画面の Link なども、選んだブラウザで開く。
        .environment(\.openURL, OpenURLAction { url in
            model.openInBrowser(url)
            return .handled
        })
        .alert(
            "Nestream",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            ),
            presenting: model.alertMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            Section {
                ForEach(SidebarPage.monitoring) { page in
                    SidebarRow(page: page)
                }
            }
            Section("設定") {
                ForEach(SidebarPage.settings) { page in
                    SidebarRow(page: page)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusCard()
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
    }
}

private struct SidebarRow: View {
    @EnvironmentObject private var model: AppModel
    let page: SidebarPage

    var body: some View {
        Label {
            HStack {
                Text(page.title)
                Spacer(minLength: 4)
                accessory
            }
        } icon: {
            SidebarIcon(page: page)
        }
        .tag(page)
    }

    @ViewBuilder
    private var accessory: some View {
        if model.hasUnsavedChanges(on: page) {
            Circle()
                .fill(.orange)
                .frame(width: 7, height: 7)
                .help("未保存の変更があります")
        } else if model.needsAttention(page) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .help("入力が必要です")
        } else if page == .dashboard, model.overall == .live {
            Text("LIVE")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.red, in: .capsule)
        } else if page == .logs, let count = model.recentErrorCount, count > 0 {
            Text("\(count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .help("直近のエラー")
        }
    }
}

/// Live status at the bottom of the sidebar; clicking it opens the dashboard.
private struct StatusCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let state = model.overall
        let timeZone = model.savedConfig.timeZoneValue ?? .current
        Button {
            model.selection = .dashboard
        } label: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let slot = model.currentSlot
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        StatusDot(color: state.color, pulsing: state == .live, size: 9)
                        Text(state.title)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if state == .live {
                            Text("LIVE")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.red, in: .capsule)
                        }
                    }
                    if state.isActive {
                        ProgressView(value: slot.progress(at: context.date))
                            .progressViewStyle(.linear)
                            .tint(state == .live ? .red : .accentColor)
                        HStack {
                            Text("\(Formatters.time(slot.start, in: timeZone))–\(Formatters.time(slot.end, in: timeZone))")
                            Spacer()
                            Text("残り \(Formatters.duration(slot.end.timeIntervalSince(context.date)))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    } else {
                        Text("配信していません")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .background(.fill.quaternary, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.separator.opacity(0.4), lineWidth: 0.5)
        }
        .help("運用画面を開く")
        .animation(.smooth, value: state)
    }
}
