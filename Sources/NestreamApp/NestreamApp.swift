import NestreamCore
import SwiftUI

@main
struct NestreamApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        // 配信は launchd 上のエージェントが担うため、ウィンドウは 1 つで十分。
        Window("Nestream", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 600)
                .task { await model.start() }
        }
        .defaultSize(width: 1000, height: 760)
        // メニューバーの項目があってもメインウインドウは起動時に開く。
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("設定…") { model.selection = model.firstIncompleteSettingsPage }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(before: .sidebar) {
                ForEach(Array(SidebarPage.allCases.enumerated()), id: \.element) { index, page in
                    Button(page.title) { model.selection = page }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
                Divider()
            }
            CommandGroup(replacing: .importExport) {
                Button("設定を書き出す…") { model.exportSettings() }
                Button("設定を読み込む…") { model.importSettings() }
            }
            CommandGroup(after: .appInfo) {
                Button("状態を更新") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
                .task { await model.start() }
        } label: {
            Image(systemName: model.overall.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Compact status panel shown from the menu bar.
private struct MenuBarContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let state = model.overall
        let timeZone = model.savedConfig.timeZoneValue ?? .current
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: state.symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(state.color)
                    .symbolEffect(.pulse, options: .repeating, isActive: state == .live)
                    .frame(width: 36, height: 36)
                    .background(state.color.opacity(0.15), in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title).font(.headline)
                    Text(model.busyMessage ?? state.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(14)

            Divider()

            TimelineView(.periodic(from: .now, by: 30)) { context in
                let slot = model.currentSlot
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(Formatters.time(slot.start, in: timeZone)) – \(Formatters.time(slot.end, in: timeZone))")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                        Spacer()
                        Text(timerInterval: context.date...max(context.date, slot.end), countsDown: true)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    DayTimeline(
                        hours: RotationSchedule.defaultHours,
                        slot: slot,
                        timeZone: timeZone,
                        now: context.date,
                        tint: state == .live ? .red : .accentColor,
                        isActive: state.isActive,
                        showsLabels: false
                    )
                }
                .padding(14)
            }

            Divider()

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if model.isEnabled {
                        Button {
                            model.open(model.status?.watchURL)
                        } label: {
                            Label("YouTube で見る", systemImage: "play.rectangle.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(model.status?.watchURL == nil)
                        Button {
                            Task { await model.stopStreaming() }
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                        }
                        .buttonStyle(.glass)
                    } else {
                        Button {
                            Task { await model.startStreaming() }
                        } label: {
                            Label("配信を開始", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.red)
                    }
                }
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(model.isBusy)
            }
            .padding(14)

            Divider()

            HStack {
                Button("Nestream を開く") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
                    .help("アプリを終了します（配信は続きます）")
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 320)
    }
}
