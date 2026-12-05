#!/bin/sh
# dist/Nestream.app を作成する。
#   Contents/MacOS/Nestream        SwiftUI アプリ
#   Contents/MacOS/nestream-agent  launchd から起動される配信エージェント
#   Contents/MacOS/go2rtc          Nest の WebRTC を RTSP に変換する (scripts/fetch-go2rtc.sh で取得)
#   Contents/Resources/Assets.car  Resources/AppIcon.icon (Icon Composer) から生成したアイコン
#
# 環境変数 (すべて省略可。配布用ビルドは .github/workflows/release.yml が指定する):
#   UNIVERSAL=1      Apple シリコンと Intel の両方で動くユニバーサルバイナリを作る
#   VERSION=2.1.0    CFBundleShortVersionString を上書きする
#   BUILD_NUMBER=42  CFBundleVersion を上書きする
#   SIGN_IDENTITY    署名に使う証明書 (例: "Developer ID Application: ..."). 省略時は ad-hoc 署名
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
APP="$ROOT/dist/Nestream.app"
UNIVERSAL=${UNIVERSAL:-0}
SIGN_IDENTITY=${SIGN_IDENTITY:--}

if [ "$UNIVERSAL" = 1 ]; then
  BUILD_ARGS="-c release --arch arm64 --arch x86_64"
  GO2RTC=$(mktemp -d)/go2rtc
  lipo -create \
    "$(sh "$ROOT/scripts/fetch-go2rtc.sh" arm64)" \
    "$(sh "$ROOT/scripts/fetch-go2rtc.sh" amd64)" \
    -output "$GO2RTC"
else
  BUILD_ARGS="-c release"
  GO2RTC=$(sh "$ROOT/scripts/fetch-go2rtc.sh")
fi

# shellcheck disable=SC2086 # BUILD_ARGS は意図的に単語分割する
swift build --package-path "$ROOT" $BUILD_ARGS
# shellcheck disable=SC2086
BIN_DIR=$(swift build --package-path "$ROOT" $BUILD_ARGS --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Nestream" "$APP/Contents/MacOS/Nestream"
cp "$BIN_DIR/nestream-agent" "$APP/Contents/MacOS/nestream-agent"
cp "$GO2RTC" "$APP/Contents/MacOS/go2rtc"
chmod 755 "$APP/Contents/MacOS/go2rtc"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi
if [ -n "${BUILD_NUMBER:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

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

# 内側の実行ファイルから順に署名する。Developer ID で署名するときは公証に必要な
# Hardened Runtime と タイムスタンプを付ける。
if [ "$SIGN_IDENTITY" = "-" ]; then
  SIGN_ARGS="--force"
else
  SIGN_ARGS="--force --options runtime --timestamp"
fi
for target in "$APP/Contents/MacOS/go2rtc" "$APP/Contents/MacOS/nestream-agent" "$APP"; do
  # shellcheck disable=SC2086
  codesign $SIGN_ARGS --sign "$SIGN_IDENTITY" "$target"
done
codesign --verify --deep --strict "$APP"
printf '%s\n' "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Nestream"))"
