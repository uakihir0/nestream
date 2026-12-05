import NestreamCore
import SwiftUI

/// One settings page. All pages edit the same draft and share the Save button.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    let page: SidebarPage

    var body: some View {
        Form {
            PageHeader(page: page, description: description)
            switch page {
            case .nest: NestSettings()
            case .youtube: YouTubeSettings()
            case .broadcast: BroadcastSettings()
            default: AdvancedSettings()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(page.title)
        .navigationSubtitle(subtitle)
        .toolbar {
            if model.hasUnsavedChanges {
                ToolbarItem(placement: .primaryAction) {
                    Button("元に戻す") { model.revertConfig() }
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.saveConfig()
                    } label: {
                        Label("保存", systemImage: "checkmark")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
    }

    private var description: String {
        switch page {
        case .nest: "Device Access で発行した OAuth 情報と、配信するカメラを指定します。"
        case .youtube: "配信先の YouTube チャンネルへアクセスするための OAuth クライアントと認証です。"
        case .broadcast: "アーカイブ枠ごとに作られる YouTube の配信と、送信する映像の設定です。"
        default: "通常は変更する必要はありません。"
        }
    }

    private var subtitle: String {
        if model.hasUnsavedChanges { return "未保存の変更があります" }
        let missing = model.config.missingFields.count
        if missing > 0 { return "未入力の項目が \(missing) 件あります" }
        return model.config.problems().first ?? "設定は完了しています"
    }
}

private struct PageHeader: View {
    let page: SidebarPage
    let description: String

    var body: some View {
        Section {
            HStack(spacing: 16) {
                Image(systemName: page.symbol)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(page.color.gradient, in: .rect(cornerRadius: 14, style: .continuous))
                    .shadow(color: page.color.opacity(0.3), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.title)
                        .font(.title2.weight(.semibold))
                    Text(description)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Nest

private struct NestSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section {
            TextField("Client ID", text: $model.config.nest.clientID, prompt: Text("….apps.googleusercontent.com"))
            SecureField("Client Secret", text: $model.config.nest.clientSecret, prompt: Text("必須"))
            SecureField("Refresh Token", text: $model.config.nest.refreshToken, prompt: Text("必須"))
        } header: {
            Text("OAuth")
        } footer: {
            FooterText {
                Text("Device Access プロジェクトに登録した Google Cloud の OAuth クライアントと、そのクライアントで取得した Refresh Token です。")
            }
        }

        Section {
            TextField("Project ID", text: $model.config.nest.projectID, prompt: Text("Device Access のプロジェクト ID"))
            TextField("Device ID", text: $model.config.nest.deviceID, prompt: Text("enterprises/…/devices/… の末尾"))
        } header: {
            Text("カメラ")
        } footer: {
            FooterText {
                Link("Device Access Console を開く", destination: URL(string: "https://console.nest.google.com/device-access/")!)
            }
        }
    }
}

// MARK: - YouTube

private struct YouTubeSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsTokenField = false

    var body: some View {
        Section {
            TextField("Client ID", text: $model.config.youtube.clientID, prompt: Text("….apps.googleusercontent.com"))
            SecureField("Client Secret", text: $model.config.youtube.clientSecret, prompt: Text("必須"))
        } header: {
            Text("OAuth クライアント")
        } footer: {
            FooterText {
                Text("種類「デスクトップアプリ」で作成し、YouTube Data API v3 を有効にしてください。同意画面がテスト中の場合は、配信に使うアカウントをテストユーザーに追加します。")
                Link("Google Cloud Console の認証情報を開く", destination: URL(string: "https://console.cloud.google.com/apis/credentials")!)
            }
        }

        Section("チャンネル") {
            LabeledContent {
                HStack(spacing: 10) {
                    if model.isAuthorizing {
                        ProgressView().controlSize(.small)
                        Button("キャンセル") { model.cancelAuthorization() }
                    } else {
                        Button(model.config.isYouTubeAuthorized ? "再認証…" : "Google で認証…") {
                            model.authorizeYouTube()
                        }
                        .disabled(!model.config.hasYouTubeClient)
                    }
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(authorizationTitle)
                        Text(authorizationDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: model.config.isYouTubeAuthorized ? "checkmark.seal.fill" : "person.badge.key")
                        .foregroundStyle(model.config.isYouTubeAuthorized ? .green : .secondary)
                }
            }
            DisclosureGroup("Refresh Token を直接入力", isExpanded: $showsTokenField) {
                SecureField("Refresh Token", text: $model.config.youtube.refreshToken, prompt: Text("通常は「Google で認証」で自動入力"))
            }
        }
    }

    private var authorizationTitle: String {
        if model.isAuthorizing { return "ブラウザで許可してください" }
        return model.config.isYouTubeAuthorized ? "認証済み" : "未認証"
    }

    private var authorizationDetail: String {
        if !model.config.hasYouTubeClient { return "先に OAuth クライアントを入力してください" }
        return model.config.isYouTubeAuthorized
            ? "配信の作成と切り替えを行えます"
            : "ブラウザでチャンネルへのアクセスを許可します"
    }
}

// MARK: - Broadcast

private struct BroadcastSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("YouTube の配信") {
            Picker("公開範囲", selection: $model.config.youtube.privacy) {
                ForEach(PrivacyStatus.allCases) { Text($0.label).tag($0) }
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("タイトル", text: $model.config.youtube.titleTemplate)
                Text(titlePreview)
                    .font(.caption)
                    .foregroundStyle(TitleTemplate.validate(model.config.youtube.titleTemplate) == nil ? Color.secondary : Color.orange)
            }
            TextField("説明", text: $model.config.youtube.description, axis: .vertical)
                .lineLimit(2...5)
            Picker(selection: $model.config.youtube.audioLanguage) {
                ForEach(AudioLanguage.options) { option in
                    Text(option.name).tag(option.code)
                }
                let current = model.config.youtube.audioLanguage
                if !current.isEmpty, !AudioLanguage.options.contains(where: { $0.code == current }) {
                    Text(AudioLanguage.name(for: current)).tag(current)
                }
                Divider()
                Text("指定しない").tag("")
            } label: {
                Text("音声の言語")
                Text("YouTube の自動字幕に使われます")
            }
        }

        Section {
            Picker("映像", selection: $model.config.video.mode) {
                ForEach(VideoMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
            if model.config.video.mode == .transcode {
                TextField("映像ビットレート", text: $model.config.video.videoBitrate, prompt: Text("4000k"))
            }
            TextField("音声ビットレート", text: $model.config.video.audioBitrate, prompt: Text("128k"))
        } header: {
            Text("映像・音声")
        } footer: {
            FooterText {
                Text("まずは「そのまま送信」を使い、YouTube Studio でキーフレーム間隔の警告が続く場合だけ再エンコードに切り替えてください。")
            }
        }

        NotificationSection()
    }

    private var titlePreview: String {
        if let error = TitleTemplate.validate(model.config.youtube.titleTemplate) {
            return error
        }
        let slot = model.currentSlot
        let title = TitleTemplate.render(
            model.config.youtube.titleTemplate,
            start: slot.start,
            end: slot.end,
            timeZone: model.config.timeZoneValue ?? .current
        )
        return "例: \(title)"
    }
}

/// Discord webhook that receives the new watch URL whenever a broadcast starts.
private struct NotificationSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let notifications = model.config.notifications
        let error = notifications.discordWebhookProblem
        Section {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Discord Webhook URL", text: $model.config.notifications.discordWebhookURL,
                          prompt: Text("https://discord.com/api/webhooks/…"))
                if let error {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
            LabeledContent("テスト") {
                Button(model.isSendingTestNotification ? "送信中…" : "テスト投稿") { model.sendTestNotification() }
                    .disabled(!notifications.isDiscordEnabled || error != nil || model.isSendingTestNotification)
            }
        } header: {
            Text("通知")
        } footer: {
            FooterText {
                Text("新しい配信が始まって URL が変わるたび（枠の切り替えや再起動のとき）に、タイトルと URL を投稿します。空欄なら通知しません。")
                Text("Webhook URL は Discord のチャンネルの「設定」→「連携サービス」→「ウェブフック」で作成できます。")
            }
        }
    }
}

// MARK: - Advanced

private struct AdvancedSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("動作") {
            Toggle(isOn: $model.config.advanced.preventSleep) {
                Text("配信中は Mac をスリープさせない")
                Text("ディスプレイはスリープしても配信は続きます")
            }
            Toggle(isOn: $model.config.advanced.useRTMPS) {
                Text("RTMPS（暗号化）で送信")
            }
            TextField("タイムゾーン", text: $model.config.advanced.timeZone, prompt: Text("Asia/Tokyo"))
        }

        BrowserSection()

        Section {
            TextField("場所", text: $model.config.advanced.ffmpegPath, prompt: Text("自動検出"))
            LabeledContent("使用する FFmpeg") {
                if let url = model.ffmpegURL {
                    Label(url.path, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                        .textSelection(.enabled)
                } else {
                    Label("見つかりません", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("FFmpeg")
        } footer: {
            FooterText {
                Text("空欄なら Homebrew の場所（/opt/homebrew/bin など）から探します。インストールは brew install ffmpeg で行えます。")
            }
        }

        Section {
            LabeledContent("設定のバックアップ") {
                HStack {
                    Button("書き出す…") { model.exportSettings() }
                    Button("読み込む…") { model.importSettings() }
                }
            }
            LabeledContent("設定と状態") {
                Button("Finder で表示") { model.revealDataFolder() }
            }
            LabeledContent("ログ") {
                Button("Finder で表示") { model.revealLogs() }
            }
        } header: {
            Text("データ")
        } footer: {
            FooterText {
                Text("書き出したファイルにはすべての設定が含まれ、Client Secret と Refresh Token も入っています。別の Mac に移すときは、読み込んだ後に「配信を開始」すると YouTube の受信用ストリームが新しく作られます。")
            }
        }
    }
}

/// Picks the browser for links and Google sign-in. Applied immediately (not part of the Save draft).
private struct BrowserSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var browsers: [BrowserChoice.Browser] = []

    var body: some View {
        Section {
            Picker("リンクを開くブラウザ", selection: $model.browserBundleID) {
                Text("システムの既定（\(BrowserChoice.systemDefaultName)）").tag("")
                if !browsers.isEmpty { Divider() }
                ForEach(browsers) { browser in
                    Label {
                        Text(browser.name)
                    } icon: {
                        Image(nsImage: icon(for: browser))
                    }
                    .tag(browser.bundleID)
                }
                // 選んだブラウザが削除された場合も選択を表示できるようにする。
                if !model.browserBundleID.isEmpty, !browsers.contains(where: { $0.bundleID == model.browserBundleID }) {
                    Text("見つかりません（\(model.browserBundleID)）").tag(model.browserBundleID)
                }
            }
        } header: {
            Text("ブラウザ")
        } footer: {
            FooterText {
                Text("Google の認証、YouTube、Studio、go2rtc、設定画面のリンクをこのブラウザで開きます。既定のブラウザを切り替えても変わりません。")
            }
        }
        .onAppear { browsers = BrowserChoice.installedBrowsers() }
    }

    private func icon(for browser: BrowserChoice.Browser) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: browser.url.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}

private struct FooterText<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
