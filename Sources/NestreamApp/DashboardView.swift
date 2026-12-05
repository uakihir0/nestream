import NestreamCore
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NoticeList()
                CameraStage()
                if !model.isEnabled, !model.savedConfig.problems().isEmpty || model.ffmpegURL == nil {
                    SetupCard()
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 24) {
                        ArchiveCard(now: context.date)
                        DetailsCard(now: context.date)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("運用")
    }
}

// MARK: - Notices

private struct NoticeList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if !model.go2rtcAvailable {
            Banner(kind: .warning, title: "go2rtc が見つかりません", message: "scripts/build-macos-app.sh で作成したアプリから起動してください。")
        }
        if model.needsRestart {
            Banner(kind: .info, title: "保存した設定は再起動後に反映されます", message: "再起動すると現在のアーカイブ枠はいったん確定されます。") {
                Button("今すぐ再起動") { Task { await model.restartStreaming() } }
                    .disabled(model.isBusy)
            }
        }
    }
}

// MARK: - Camera stage

/// Camera picture with the main controls floating on Liquid Glass.
private struct CameraStage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let state = model.overall
        // 高さを固定した土台に重ね、映像の縦横比に関係なく枠の大きさをそろえる。
        Color.black
            .frame(maxWidth: .infinity)
            .frame(height: 380)
            .overlay {
                if model.previewMode == .live, model.cameraPorts != nil {
                    ZStack {
                        if !model.isLivePlaying { placeholder }
                        if let ports = model.warmPorts {
                            LiveVideoView(ports: ports, onPlaying: model.setLivePlaying, onLog: model.logLiveView)
                                .id(ports.api)
                                .opacity(model.isLivePlaying ? 1 : 0)
                                .allowsHitTesting(false)
                        }
                    }
                } else if let snapshot = model.snapshot {
                    Image(nsImage: snapshot)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    placeholder
                }
            }
            .overlay {
                // 下端の操作部品が映像に埋もれないように薄く暗くする。
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.55), .init(color: .black.opacity(0.45), location: 1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        .clipShape(.rect(cornerRadius: 26, style: .continuous))
        .overlay(alignment: .topLeading) { StatusChip(state: state).padding(16) }
        .overlay(alignment: .topTrailing) {
            if model.cameraPorts != nil || (model.previewMode == .hidden && model.isCameraAvailable) {
                PreviewModeMenu().padding(16)
            }
        }
        .overlay(alignment: .bottom) { ControlBar().padding(16) }
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        .animation(.smooth, value: model.snapshot == nil)
        .animation(.smooth, value: model.isLivePlaying)
        .task {
            // 映像の取得元（エージェントかプレビュー）と更新方法の変化に毎秒追従する。
            while !Task.isCancelled {
                await model.updateCamera()
                try? await Task.sleep(for: .seconds(1))
            }
            // ウインドウを閉じたら、カメラ表示のために起動したものを止める。
            await model.stopCamera()
        }
    }

    private var placeholder: some View {
        Placeholder(
            state: model.overall,
            error: model.status?.lastError ?? model.previewError,
            isBusy: model.isBusy,
            isConnecting: model.cameraPorts != nil || model.previewError != nil,
            isHidden: model.previewMode == .hidden && model.isCameraAvailable
        )
    }
}

/// Chooses between live video and still frames every 1 or 5 seconds.
private struct PreviewModeMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Menu {
            Picker("カメラ映像の更新", selection: $model.previewMode) {
                ForEach(PreviewMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(model.previewMode.label, systemImage: model.previewMode.symbol)
                .font(.callout)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("カメラ映像の更新方法を選ぶ")
    }
}

private struct Placeholder: View {
    let state: OverallState
    let error: String?
    let isBusy: Bool
    /// 停止中にプレビューでカメラへ接続している。
    var isConnecting = false
    /// プレビューを非表示にしている。
    var isHidden = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.2), Color(white: 0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [state.color.opacity(0.28), .clear],
                center: .center,
                startRadius: 10,
                endRadius: 420
            )
            VStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.white.opacity(0.55))
                    .symbolEffect(.pulse, options: .repeating, isActive: (state.isActive || isConnecting) && !isBusy)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 460)
            }
            .padding(.bottom, 40)
        }
    }

    private var showsError: Bool {
        switch state {
        case .recovering, .needsAttention: error != nil
        case .stopped: isConnecting && error != nil
        default: false
        }
    }

    private var symbol: String {
        if isHidden { return "eye.slash" }
        if showsError { return "exclamationmark.triangle" }
        return state == .stopped && !isConnecting ? "video.slash" : "video"
    }

    private var title: String {
        if isHidden { return "プレビューは非表示です" }
        return switch state {
        case .stopped where isConnecting: showsError ? "カメラに接続できません" : "カメラの映像を取得しています"
        case .stopped: "カメラは停止中です"
        case .recovering, .needsAttention, .notResponding: state.title
        default: "カメラの映像を取得しています"
        }
    }

    private var message: String {
        if isHidden { return "右上のメニューから表示できます。配信には影響しません。" }
        if showsError { return error ?? state.detail }
        if state == .stopped, isConnecting { return "高画質になるまで数秒かかります。配信はまだ始まっていません。" }
        return state.detail
    }
}

private struct StatusChip: View {
    let state: OverallState

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(color: state.color, pulsing: state == .live)
            Text(state == .live ? "LIVE" : state.title)
                .font(.callout.weight(.semibold))
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(state == .live ? .regular.tint(.red.opacity(0.55)) : .regular, in: .capsule)
        .animation(.smooth, value: state)
    }
}

private struct ControlBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 10) {
                if model.isEnabled {
                    Group {
                        Button {
                            model.open(model.status?.watchURL)
                        } label: {
                            Label("YouTube で見る", systemImage: "play.rectangle.fill")
                        }
                        .disabled(model.status?.watchURL == nil)
                        .help("YouTube で配信を開く")

                        Button {
                            model.open(model.status?.studioURL)
                        } label: {
                            Label("Studio", systemImage: "slider.horizontal.below.rectangle")
                        }
                        .disabled(model.status?.studioURL == nil)
                        .help("YouTube Studio のライブ管理画面を開く")

                        Button {
                            model.openCameraPreview()
                        } label: {
                            Label("go2rtc", systemImage: "web.camera")
                        }
                        .help("go2rtc のプレビューを開く")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                } else if model.isPreviewing {
                    Button {
                        model.openCameraPreview()
                    } label: {
                        Label("ライブ映像", systemImage: "web.camera")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help("go2rtc のプレビューでライブ映像を開く")
                }

                Spacer()

                if let message = model.busyMessage {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(message).font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .glassEffect(.regular, in: .capsule)
                } else if model.isEnabled {
                    Button {
                        Task { await model.restartStreaming() }
                    } label: {
                        Label("再起動", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help("設定を読み直してエージェントを再起動")

                    Button {
                        Task { await model.stopStreaming() }
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                } else {
                    Button {
                        Task { await model.startStreaming() }
                    } label: {
                        Label("配信を開始", systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.red)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.extraLarge)
            .font(.headline)
        }
        .animation(.smooth, value: model.isEnabled)
        .animation(.smooth, value: model.busyMessage)
    }
}

// MARK: - Setup

private struct SetupCard: View {
    @EnvironmentObject private var model: AppModel

    private struct Step: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let done: Bool
        let action: (label: String, run: @MainActor () -> Void)
    }

    var body: some View {
        let config = model.savedConfig
        let steps = [
            Step(id: 1, title: "Nest の認証情報", detail: "Device Access の OAuth 情報とデバイス ID", done: config.isNestConfigured,
                 action: ("入力", { model.selection = .nest })),
            Step(id: 2, title: "YouTube の OAuth クライアント", detail: "Google Cloud の「デスクトップアプリ」クライアント", done: config.hasYouTubeClient,
                 action: ("入力", { model.selection = .youtube })),
            Step(id: 3, title: "YouTube チャンネルへのアクセス", detail: "ブラウザで Google アカウントを認証", done: config.isYouTubeAuthorized,
                 action: ("認証", { model.selection = .youtube })),
            Step(id: 4, title: "FFmpeg", detail: "brew install ffmpeg", done: model.ffmpegURL != nil,
                 action: ("コマンドをコピー", { copyToPasteboard("brew install ffmpeg") })),
        ]
        let completed = steps.filter(\.done).count

        SectionCard(title: "はじめに", subtitle: "\(completed) / \(steps.count) 完了") {
            ForEach(steps) { step in
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(step.done ? AnyShapeStyle(.green) : AnyShapeStyle(.quaternary))
                        if step.done {
                            Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                        } else {
                            Text("\(step.id)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title).foregroundStyle(step.done ? .secondary : .primary)
                        Text(step.detail).font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if !step.done {
                        Button(step.action.label) { step.action.run() }
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                if step.id != steps.count {
                    Divider().padding(.leading, 54)
                }
            }
            let others = config.problems().filter { !$0.hasPrefix("未入力") }
            ForEach(others, id: \.self) { problem in
                Divider()
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .padding(16)
            }
        }
    }
}

// MARK: - Archive

private struct ArchiveCard: View {
    @EnvironmentObject private var model: AppModel
    let now: Date

    var body: some View {
        let slot = model.currentSlot
        let timeZone = model.savedConfig.timeZoneValue ?? .current
        let state = model.overall
        SectionCard(title: "アーカイブ", subtitle: "枠ごとに別の動画として残ります") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.isActive ? "現在の枠" : "開始すると記録される枠")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(Formatters.time(slot.start, in: timeZone)) – \(Formatters.time(slot.end, in: timeZone))")
                            .font(.system(.title, design: .rounded, weight: .semibold))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("次の切替 \(Formatters.dayAndTime(slot.end, in: timeZone))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(timerInterval: now...max(now, slot.end), countsDown: true)
                            .font(.system(.title, design: .rounded, weight: .semibold))
                    }
                }
                .monospacedDigit()
                DayTimeline(
                    hours: RotationSchedule.defaultHours,
                    slot: slot,
                    timeZone: timeZone,
                    now: now,
                    tint: state == .live ? .red : .accentColor,
                    isActive: state.isActive
                )
            }
            .padding(16)
        }
    }
}

// MARK: - Details

private struct DetailsCard: View {
    @EnvironmentObject private var model: AppModel
    let now: Date

    private var agentDescription: String {
        switch model.agentState {
        case .notInstalled: "停止中"
        case .waiting: "再起動を待っています"
        case .running(let pid): "launchd で常駐中（pid \(pid)）"
        }
    }

    private var cameraDescription: String? {
        if model.previewMode == .live {
            return model.isLivePlaying ? "リアルタイムで表示中" : nil
        }
        return model.snapshotDate.map { "\(Formatters.relative($0))に取得（\(model.previewMode.label)）" }
    }

    var body: some View {
        let state = model.overall
        let status = state.isActive ? model.status : nil
        let config = model.savedConfig
        let error = status.flatMap { status in status.lastError.map { ($0, status.lastErrorAt) } }

        SectionCard(title: "配信") {
            InfoRow(label: "エージェント", symbol: "gearshape.2") {
                HStack(spacing: 6) {
                    StatusDot(color: state.color, pulsing: state == .live)
                    Text(agentDescription).foregroundStyle(.secondary)
                }
            }
            InfoRow(label: "YouTube", symbol: "play.rectangle") {
                if let url = status?.watchURL {
                    Link(url.absoluteString, destination: url)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            InfoRow("映像", "\(config.video.mode.shortLabel)・\(config.video.mode == .copy ? "音声のみ AAC に変換" : config.video.videoBitrate)", symbol: "film")
            InfoRow("公開範囲", config.youtube.privacy.label, symbol: "eye")
            InfoRow("稼働時間", status.map { Formatters.duration(now.timeIntervalSince($0.startedAt)) } ?? "—", symbol: "clock")
            InfoRow(
                "再接続",
                status.map { "FFmpeg \($0.ffmpegRestarts) 回・go2rtc \($0.go2rtcRestarts) 回" } ?? "—",
                symbol: "arrow.triangle.2.circlepath",
                showsDivider: error != nil || cameraDescription != nil
            )
            if let cameraDescription {
                InfoRow("カメラ映像", cameraDescription, symbol: "photo", showsDivider: error != nil)
            }
            if let (message, date) = error {
                InfoRow(label: "最後のエラー", symbol: "exclamationmark.triangle", showsDivider: false) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(message)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if let date {
                                Text(Formatters.relative(date)).font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                        Button("ログ") { model.selection = .logs }
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}
