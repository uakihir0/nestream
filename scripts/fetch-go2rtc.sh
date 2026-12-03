#!/bin/sh
# 同梱する go2rtc を公式リリースから取得し、SHA256 を検証して vendor/ に置く。
# バージョンを上げるときは VERSION と両アーキテクチャのハッシュを更新する
# (GitHub のリリースページに各アセットの sha256 が表示される)。
set -eu

VERSION=1.10.0
SHA256_arm64=637090072bef360f373de716e5db8764f609282b871e2efaf942d2e5504fac2b
SHA256_amd64=a3beaa83b66c66f53e8558e345928486bc44c211723be4933db7606d36480d59

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
DEST="$ROOT/vendor/go2rtc"
ARCH=${1:-$(uname -m)}
case "$ARCH" in
  arm64 | aarch64) ARCH=arm64; EXPECTED=$SHA256_arm64 ;;
  x86_64 | amd64) ARCH=amd64; EXPECTED=$SHA256_amd64 ;;
  *) echo "unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

BINARY="$DEST/go2rtc-$VERSION-$ARCH"
if [ -x "$BINARY" ]; then
  printf '%s\n' "$BINARY"
  exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ARCHIVE="$WORK/go2rtc.tar.gz"
curl -fsSL -o "$ARCHIVE" \
  "https://github.com/AlexxIT/go2rtc/releases/download/v$VERSION/go2rtc_darwin_$ARCH.tar.gz"

ACTUAL=$(shasum -a 256 "$ARCHIVE" | cut -d ' ' -f 1)
if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "checksum mismatch for go2rtc $VERSION ($ARCH): $ACTUAL" >&2
  exit 1
fi

tar -xzf "$ARCHIVE" -C "$WORK"
mkdir -p "$DEST"
mv "$WORK/go2rtc_darwin_$ARCH" "$BINARY"
chmod 755 "$BINARY"
printf '%s\n' "$BINARY"
