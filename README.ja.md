# Nestream

[English](README.md) | 日本語

Nest Cam の映像を YouTube Live へ常時配信し、毎日 `02:00`、`10:00`、`18:00`（JST）に
配信枠を切り替えて、枠ごとに個別のアーカイブを残す macOS アプリです。

配信処理は launchd に登録された常駐エージェントとして Mac 上で
直接動くため、アプリを閉じても配信は続き、クラッシュ時やログイン時は launchd が自動で
再起動します。

```text
Nest Cam ──WebRTC──> go2rtc ──RTSP(127.0.0.1)──> FFmpeg ──RTMPS──> YouTube Live
                       ↑                            ↑
                       └──── nestream-agent (launchd) ┘ ← YouTube Live Streaming API
                                   │
                         status.json / agent.log
                                   │
                           Nestream.app（設定・状態表示）
```

## 必要なもの

- macOS 26 以降（UI に Liquid Glass を使用）
- FFmpeg（`brew install ffmpeg`）
- 電源に接続した、Device Access に対応した Nest Cam
- Google Device Access のプロジェクトと Nest の OAuth 情報
- ライブ配信を有効にした YouTube チャンネル
- YouTube Data API v3 を有効にした Google Cloud プロジェクトと、
  種類「デスクトップアプリ」の OAuth クライアント

go2rtc はアプリに同梱されます（ビルド時にバージョンを固定して取得し、SHA256 を検証します）。

## ダウンロード

[Releases](https://github.com/uakihir0/nestream/releases) から `Nestream-<バージョン>.zip` を
ダウンロードして展開し、`Nestream.app` を「アプリケーション」フォルダに移します。Apple シリコンと
Intel のどちらの Mac でも動きます。

Apple の公証を受けていないビルドは、初回の起動がブロックされます。一度開こうとしてから
「システム設定」→「プライバシーとセキュリティ」で「このまま開く」を押してください。ターミナルで
`xattr -dr com.apple.quarantine /Applications/Nestream.app` を実行しても開けるようになります。

`v*` のタグ（例: `v2.0.0`）を push すると、[.github/workflows/release.yml](.github/workflows/release.yml)
がビルドしてリリースを公開します。Developer ID で署名・公証するための Secrets はファイル冒頭に
書いてあります。

## アプリの作成と初期設定

```bash
sh scripts/build-macos-app.sh
```

`dist/Nestream.app` が作成されます。起動したら次の順で設定します。

1. 「設定」で Nest の 5 項目と YouTube の Client ID / Client Secret を入力して保存する
2. 「Google で認証」を押し、ブラウザで YouTube チャンネルへのアクセスを許可する
3. 「運用」で「開始」を押す

Google Cloud の OAuth 同意画面がテスト中の場合は、配信に使う Google アカウントを
テストユーザーに追加してください。

メニューバーのアイコンからも状態の確認と開始・停止ができます。

Google の認証や YouTube などのリンクを開くブラウザは、「詳細」→「ブラウザ」で選べます。
既定のブラウザを切り替えて使っている場合でも、ここで選んだブラウザで開きます。

## 動作のしくみ

### 常駐エージェント

「開始」を押すと、アプリは `nestream-agent` と `go2rtc` を
`~/Library/Application Support/Nestream/bin/` にコピーし、
`~/Library/LaunchAgents/local.nestream.agent.plist` を登録します。

- `KeepAlive` により、エージェントが落ちても launchd が再起動する
- `RunAtLoad` により、Mac にログインすると自動で配信を再開する
  （無人運用する場合は自動ログインを有効にしてください）
- 配信中は Mac のアイドルスリープを抑止する（設定の「詳細」でオフにできます）
- 「停止」で登録を解除する。エージェントは現在の配信枠を確定してから終了する

エージェントは go2rtc と FFmpeg を子プロセスとして監視し、終了したら自動で再起動します。
YouTube API のエラーが続く場合は、再試行の間隔を最大 2 分まで延ばします。

### アーカイブの切り替え

切替時刻には次の順で処理します。

```text
現在の Broadcast を complete
  -> FFmpeg を停止
  -> 次の Broadcast を作成して再利用ストリームに bind
  -> FFmpeg を再接続
  -> YouTube の ingest が active になったら live へ transition
```

RTMP を切断するだけでなく API で `complete` へ遷移させるため、8 時間ごとの枠が別々の
アーカイブとして残ります。途中で停止した場合も、その時点で配信枠を確定します。
再起動したときは保存した状態を確認し、同じ枠なら配信を継続し、前の枠のものなら確定して
から現在の枠を始めます。

### 映像モード

- そのまま送信（`copy`）: Nest の H.264 をそのまま送り、音声だけ AAC に変換します。低負荷です。
- 再エンコード（`transcode`）: H.264 を再エンコードし、キーフレーム間隔を 2 秒にそろえます。

まずは「そのまま送信」を使い、YouTube Studio でキーフレーム間隔の警告が続く場合だけ
再エンコードに切り替えてください。

Nest の映像は接続直後は 640x360 で、数秒後に 1920x1080 へ上がります。エージェントは
最高画質になるのを待ってから YouTube への送信を始めるので、YouTube には最初から最高画質で
届きます。さらにカメラとの接続を 1 本余分に保つため、枠の切り替えで FFmpeg をつなぎ直しても
画質は下がりません。

### カメラのプレビュー

配信していない間は、アプリが専用の go2rtc（ポート `1985` / `8555`）を起動して、運用画面に
カメラの映像を表示します。配信の開始時、ウインドウを閉じたとき、アプリの終了時に止まります。
配信中はエージェントが取得している映像を表示します。

映像の更新方法は、カメラ映像の右上のメニューで選べます。

| モード | しくみ |
| --- | --- |
| リアルタイム（既定） | MSE でライブ再生します。go2rtc は Nest に接続した時点の 640x360 のヘッダーを使い続けるため、FFmpeg（copy）を通してから再生します |
| 1 秒ごと | FFmpeg が映像をデコードし、1 秒ごとに JPEG を書き出します |
| 5 秒ごと | 同上。キーフレームだけをデコードするので、CPU 負荷はごくわずかです |
| 非表示 | 何も表示せず、プレビュー用の処理も動かしません。配信には影響しません |

### ネットワーク

go2rtc の API（`1984`）と RTSP（`8554`）は `127.0.0.1` だけで待ち受けます。Nest との
接続は外向きの WebRTC なので、受信用のポートは開きません。go2rtc の設定ファイルには
環境変数のプレースホルダーだけを書き、秘密情報は go2rtc の起動時に環境変数で渡します。

## ファイルの場所

| パス | 内容 |
| --- | --- |
| `~/Library/Application Support/Nestream/config.json` | 設定（秘密情報を含むため `0600`） |
| `~/Library/Application Support/Nestream/state.json` | 再利用ストリームと配信中の枠（ストリームキーを含むため `0600`） |
| `~/Library/Application Support/Nestream/status.json` | エージェントの現在の状態（アプリが表示に使う） |
| `~/Library/Logs/Nestream/agent.log` | エージェント・go2rtc・FFmpeg のログ（5 MB ごとにローテーション） |
| `~/Library/Logs/Nestream/preview.log` | アプリのカメラプレビューのログ |

## Discord への通知

「配信と映像」→「通知」に Discord の Webhook URL を入力すると、新しい配信が始まって URL が変わるたび
（枠の切り替えや再起動のとき）に、タイトルと視聴 URL をそのチャンネルに投稿します。投稿はエージェントが
行うので、アプリを閉じていても届きます。Webhook URL は Discord のチャンネルの「設定」→「連携サービス」→
「ウェブフック」で作成でき、「テスト投稿」で届くか確かめられます。

## 設定のバックアップ

「ファイル」→「設定を書き出す…」ですべての設定を JSON ファイルに保存し、「設定を読み込む…」で
現在の設定をそのファイルの内容に置き換えます。「詳細」→「データ」にも同じボタンがあります。
ファイルには Client Secret と Refresh Token が含まれ、`0600` で保存されるので、安全な場所に
保管してください。`config.json` をそのまま読み込むこともできます。YouTube の受信用ストリームは
含まれず、読み込んだ後に初めて配信を開始したときに新しく作られます。

## ターミナルから使う

アプリを使わずに `nestream-agent` だけで運用することもできます。`config.json` を用意してから
実行してください（項目はアプリが保存するものと同じです）。

```bash
swift build -c release
export NESTREAM_GO2RTC="$(sh scripts/fetch-go2rtc.sh)"   # vendor/go2rtc/ に取得
.build/release/nestream-agent check        # 設定と FFmpeg / go2rtc を確認
.build/release/nestream-agent authorize    # ブラウザで YouTube を認証して保存
.build/release/nestream-agent start        # launchd に登録して配信開始
.build/release/nestream-agent status
.build/release/nestream-agent stop
```

`NESTREAM_HOME` を指定すると、`~/Library/Application Support/Nestream` の代わりに
そのディレクトリを使います（開発・検証用）。

## 開発

```bash
swift test
sh scripts/fetch-go2rtc.sh                       # 開発中は vendor/go2rtc を使用
swift build && .build/debug/Nestream             # エージェントも同時にビルドされる
```

| ターゲット | 役割 |
| --- | --- |
| `NestreamCore` | 設定、スケジュール、YouTube API / OAuth、監督処理、launchd 制御 |
| `NestreamAgent` | `nestream-agent` コマンド |
| `NestreamApp` | SwiftUI アプリ |

アプリアイコンは `Resources/AppIcon.icon`（Icon Composer 形式）です。Xcode 付属の Icon Composer で開いて編集でき、ビルド時に actool でコンパイルされます。
go2rtc のバージョンを上げるときは `scripts/fetch-go2rtc.sh` の `VERSION` と SHA256 を更新します。
