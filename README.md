# Nestream

English | [日本語](README.ja.md)

A macOS app that streams a Nest Cam to YouTube Live around the clock, switching to a new
broadcast every day at `02:00`, `10:00`, and `18:00` (JST) so that each slot is kept as a
separate archive.

Streaming runs directly on the Mac as a resident agent registered with launchd, so it keeps
going after you close the app, and launchd restarts it automatically after a crash or at login.

```text
Nest Cam ──WebRTC──> go2rtc ──RTSP(127.0.0.1)──> FFmpeg ──RTMPS──> YouTube Live
                       ↑                            ↑
                       └──── nestream-agent (launchd) ┘ ← YouTube Live Streaming API
                                   │
                         status.json / agent.log
                                   │
                           Nestream.app (settings & status)
```

## Requirements

- macOS 26 or later (the UI uses Liquid Glass)
- FFmpeg (`brew install ffmpeg`)
- A Nest Cam that supports Device Access, connected to power
- A Google Device Access project and Nest OAuth credentials
- A YouTube channel with live streaming enabled
- A Google Cloud project with the YouTube Data API v3 enabled, and an OAuth client of type
  "Desktop app"

go2rtc is bundled with the app (a pinned version is downloaded at build time and its SHA256
is verified).

## Download

Download `Nestream-<version>.zip` from [Releases](https://github.com/uakihir0/nestream/releases),
unzip it, and move `Nestream.app` to `/Applications`. It runs on both Apple silicon and Intel Macs.

Builds that are not notarized by Apple are blocked the first time you open them. Open the app once,
then go to **System Settings > Privacy & Security** and click **Open Anyway**. You can also run
`xattr -dr com.apple.quarantine /Applications/Nestream.app` in Terminal.

Pushing a `v*` tag (e.g. `v2.0.0`) builds and publishes a release with
[.github/workflows/release.yml](.github/workflows/release.yml). The comments in that file list
the secrets needed for Developer ID signing and notarization.

## Building and initial setup

```bash
sh scripts/build-macos-app.sh
```

This creates `dist/Nestream.app`. After launching it, set it up in this order (the UI is in
Japanese; labels are shown in parentheses):

1. In **Settings** (設定), enter the five Nest fields and the YouTube Client ID / Client Secret, then save
2. Click **Sign in with Google** (Google で認証) and allow access to your YouTube channel in the browser
3. In **Operation** (運用), click **Start** (開始)

If the OAuth consent screen in Google Cloud is in testing mode, add the Google account used
for streaming as a test user.

You can also check the status and start/stop streaming from the menu bar icon.

The browser used for Google sign-in and links (YouTube, Studio, go2rtc) can be chosen under
**Advanced** (詳細) > **Browser** (ブラウザ). It stays the same even if you switch the system's
default browser.

## How it works

### Resident agent

When you click **Start**, the app copies `nestream-agent` and `go2rtc` to
`~/Library/Application Support/Nestream/bin/` and registers
`~/Library/LaunchAgents/local.nestream.agent.plist`.

- With `KeepAlive`, launchd restarts the agent if it exits
- With `RunAtLoad`, streaming resumes automatically when you log in to the Mac
  (enable automatic login for unattended operation)
- Idle sleep is prevented while streaming (can be turned off under **Advanced** (詳細) in Settings)
- **Stop** (停止) unregisters the agent. The agent finalizes the current broadcast before exiting

The agent supervises go2rtc and FFmpeg as child processes and restarts them when they exit.
If YouTube API errors persist, the retry interval backs off up to 2 minutes.

### Archive rotation

At each switch time, the agent does the following:

```text
complete the current Broadcast
  -> stop FFmpeg
  -> create the next Broadcast and bind it to the reusable stream
  -> reconnect FFmpeg
  -> transition to live once YouTube ingest becomes active
```

Because broadcasts are moved to `complete` through the API rather than just dropping the RTMP
connection, each 8-hour slot is kept as a separate archive. If streaming is stopped midway, the
current broadcast is finalized at that point. On restart, the agent checks the saved state: if
it belongs to the same slot, streaming continues; if it belongs to a previous slot, it is
finalized and the current slot is started.

### Video modes

- Pass-through (`copy`): sends Nest's H.264 as-is and converts only the audio to AAC. Low CPU usage.
- Re-encode (`transcode`): re-encodes H.264 with a fixed 2-second keyframe interval.

Start with pass-through, and switch to re-encode only if YouTube Studio keeps warning about the
keyframe interval.

Nest starts every stream at 640x360 and raises it to 1920x1080 a few seconds later. The agent
waits for the full resolution before it starts sending to YouTube, so YouTube receives the full
resolution from the first frame. It also keeps one extra connection to the camera open, so
reconnecting FFmpeg at each archive rotation does not drop the resolution again.

### Camera preview

While streaming is stopped, the app runs its own go2rtc (ports `1985` / `8555`) so you can see
the camera on the dashboard. It stops when you start streaming, close the window, or quit the app.
While streaming, the dashboard shows the agent's camera feed instead.

Choose how the picture updates from the menu at the top right of the camera:

| Mode | How it works |
| --- | --- |
| Real-time (default) | Live video over MSE. The stream is passed through FFmpeg (copy) first, because go2rtc keeps the 640x360 header from when Nest connected |
| Every second | FFmpeg decodes the stream and writes a JPEG every second |
| Every 5 seconds | Same, but only keyframes are decoded, which uses very little CPU |
| Hidden | Shows nothing and runs no preview processes. Streaming is not affected |

### Network

The go2rtc API (`1984`) and RTSP (`8554`) listen on `127.0.0.1` only. The connection to Nest is
outbound WebRTC, so no inbound ports are opened. The go2rtc config file contains only
environment variable placeholders; secrets are passed as environment variables when go2rtc
starts.

## File locations

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/Nestream/config.json` | Settings (`0600`, contains secrets) |
| `~/Library/Application Support/Nestream/state.json` | Reusable stream and current broadcast (`0600`, contains the stream key) |
| `~/Library/Application Support/Nestream/status.json` | Current agent status (used by the app for display) |
| `~/Library/Logs/Nestream/agent.log` | Agent, go2rtc, and FFmpeg logs (rotated every 5 MB) |
| `~/Library/Logs/Nestream/preview.log` | Logs of the app's camera preview |

## Discord notifications

Enter a Discord webhook URL under **Broadcast & Video** (配信と映像) > **Notifications** (通知) to post
the title and watch URL whenever a new broadcast starts and the URL changes (at each archive rotation
or restart). The agent posts it, so it works while the app is closed. Create the URL in the Discord
channel's **Settings > Integrations > Webhooks**, and use **Send Test** (テスト投稿) to check it.

## Backing up settings

**File > Export Settings…** (設定を書き出す…) saves all settings to a JSON file, and **File > Import
Settings…** (設定を読み込む…) replaces the current settings with one. The same buttons are under
**Advanced** (詳細) > Data. The file contains the Client Secrets and Refresh Tokens and is saved with
`0600` permissions, so keep it somewhere safe. A plain `config.json` can also be imported. The
YouTube ingest stream is not included; a new one is created the first time you start streaming.

## Using it from the terminal

You can also run `nestream-agent` on its own without the app. Prepare `config.json` first
(the fields are the same as those the app saves).

```bash
swift build -c release
export NESTREAM_GO2RTC="$(sh scripts/fetch-go2rtc.sh)"   # downloads into vendor/go2rtc/
.build/release/nestream-agent check        # verify settings and FFmpeg / go2rtc
.build/release/nestream-agent authorize    # authorize YouTube in the browser and save
.build/release/nestream-agent start        # register with launchd and start streaming
.build/release/nestream-agent status
.build/release/nestream-agent stop
```

Setting `NESTREAM_HOME` makes it use that directory instead of
`~/Library/Application Support/Nestream` (for development and testing).

## Development

```bash
swift test
sh scripts/fetch-go2rtc.sh                       # vendor/go2rtc is used during development
swift build && .build/debug/Nestream             # the agent is built at the same time
```

| Target | Role |
| --- | --- |
| `NestreamCore` | Settings, scheduling, YouTube API / OAuth, supervision, launchd control |
| `NestreamAgent` | The `nestream-agent` command |
| `NestreamApp` | SwiftUI app |

The app icon is `Resources/AppIcon.icon` (Icon Composer format). You can edit it with Icon
Composer, which ships with Xcode; it is compiled with actool at build time.
To update go2rtc, change `VERSION` and the SHA256 in `scripts/fetch-go2rtc.sh`.
