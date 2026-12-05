#!/bin/sh
# dist/Nestream.app を配布用の zip にまとめる (先に scripts/build-macos-app.sh を実行する)。
#   dist/Nestream-<version>.zip
#   dist/Nestream-<version>.zip.sha256
#
# 次の環境変数がそろっていれば Apple の公証を受け、チケットを .app に添付してから zip にする。
# (Developer ID で署名したビルドが必要。省略時は公証せずに zip にする)
#   APPLE_ID              Apple Account のメールアドレス
#   APPLE_TEAM_ID         Developer Team ID
#   APPLE_APP_PASSWORD    App 用パスワード (appleid.apple.com で発行)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
APP="$ROOT/dist/Nestream.app"
VERSION=${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")}
ZIP="$ROOT/dist/Nestream-$VERSION.zip"

[ -d "$APP" ] || { echo "$APP がありません。先に scripts/build-macos-app.sh を実行してください" >&2; exit 1; }

if [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  SUBMISSION=$(mktemp -d)/Nestream.zip
  ditto -c -k --keepParent "$APP" "$SUBMISSION"
  xcrun notarytool submit "$SUBMISSION" \
    --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" \
    --wait --timeout 30m
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
else
  echo "公証の認証情報がないため、公証せずに zip にします" >&2
fi

rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd "$(dirname "$ZIP")" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
printf '%s\n' "$ZIP"
