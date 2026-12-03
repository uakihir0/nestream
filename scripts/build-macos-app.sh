#!/bin/sh
# dist/Nestream.app を作成する。
#   Contents/MacOS/Nestream        SwiftUI アプリ
#   Contents/MacOS/nestream-agent  launchd から起動される配信エージェント
#   Contents/MacOS/go2rtc          Nest の WebRTC を RTSP に変換する (scripts/fetch-go2rtc.sh で取得)
#   Contents/Resources/Assets.car  Resources/AppIcon.icon (Icon Composer) から生成したアイコン
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
APP="$ROOT/dist/Nestream.app"

GO2RTC=$(sh "$ROOT/scripts/fetch-go2rtc.sh")

swift build --package-path "$ROOT" -c release
BIN_DIR=$(swift build --package-path "$ROOT" -c release --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nestream" "$APP/Contents/MacOS/Nestream"
cp "$BIN_DIR/nestream-agent" "$APP/Contents/MacOS/nestream-agent"
cp "$GO2RTC" "$APP/Contents/MacOS/go2rtc"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# Icon Composer のアイコン (Liquid Glass) を Assets.car と互換用の .icns にコンパイルする。
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool "$ROOT/Resources/AppIcon.icon" \
    --compile "$APP/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$(mktemp -d)/icon.plist" >/dev/null
else
  echo "warning: actool (Xcode) が見つからないため、アイコンなしで作成します" >&2
fi

# 内側の実行ファイルから順に署名する (ad-hoc)。
codesign --force --sign - "$APP/Contents/MacOS/go2rtc"
codesign --force --sign - "$APP/Contents/MacOS/nestream-agent"
codesign --force --sign - "$APP"
printf '%s\n' "Built $APP"
