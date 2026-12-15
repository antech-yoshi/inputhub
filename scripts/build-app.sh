#!/bin/bash
# InputHub.app をビルドして署名する。
#
#   scripts/build-app.sh            → build/InputHub.app を作る
#   scripts/build-app.sh --install  → さらに /Applications へ入れて起動し直す
#   scripts/build-app.sh --install --window-move
#                                   → --install より後ろの引数は、起動するアプリに渡す
#
# 署名について:
#   アクセシビリティの許可は「アプリの署名」に結び付く。キーチェーンに開発用の証明書
#   （Apple Development など）があればそれで署名するので、作り直しても許可はそのまま残る。
#   無ければアドホック署名になり、作り直すたびに許可の付け直しが必要になる。
#   CODESIGN_IDENTITY で証明書を指定でき、CODESIGN_IDENTITY=- でアドホック署名を強制できる。
#   アプリの中から更新するときも、新しい版がいま動いている InputHub と同じ証明書で署名されているかを確かめるので、
#   アドホック署名の版は、アプリの中から更新できない。
#
# 版の番号（CFBundleVersion）は、いまのコミットの日時（UTC、例 20261214.063012）にし、更新を探しに行く
# GitHub のリポジトリを origin の URL から入れる（scripts/app-version.sh）。Release に上げるときは scripts/release.sh。

set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/app-version.sh

APP="build/InputHub.app"
INSTALL_DIR="/Applications"

echo "▸ ビルド"
swift build -c release --product InputHub
BIN="$(swift build -c release --show-bin-path)/InputHub"

echo "▸ アイコン"
if [ ! -f Resources/AppIcon.icns ] || [ scripts/make-icon.swift -nt Resources/AppIcon.icns ]; then
  mkdir -p build/AppIcon.iconset
  swift scripts/make-icon.swift build/icon-1024.png >/dev/null
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" build/icon-1024.png --out "build/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" build/icon-1024.png --out "build/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

echo "▸ .app を組み立て"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/InputHub"
cp Resources/Info.plist "$APP/Contents/Info.plist"
app_stamp_info "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "▸ 署名"
IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/Apple Development|Developer ID Application|Mac Developer/ { print $2; exit }')"
fi

sign() {
  # キーチェーンの確認ダイアログで止まり続けないよう、30 秒で打ち切る
  codesign --force --sign "$1" --timestamp=none "$APP" &
  local pid=$! waited=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 0.5
    waited=$((waited + 1))
    if [ "$waited" -ge 60 ]; then
      kill "$pid" 2>/dev/null || true
      return 124
    fi
  done
  wait "$pid"
}

if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ] && sign "$IDENTITY"; then
  echo "  開発用の証明書で署名しました（作り直しても許可は残ります）"
else
  codesign --force --sign - "$APP"
  echo "  アドホック署名です（作り直すたびにアクセシビリティの許可を付け直す必要があります）"
fi
codesign --verify --strict "$APP"
echo "✓ $APP（版 $APP_BUILD${APP_COMMIT:+、コミット $APP_COMMIT}）"
[ -n "$APP_REPOSITORY" ] || echo "  （origin が GitHub ではないため、このアプリは新しい版を探しません）"

if [ "${1:-}" = "--install" ]; then
  shift
  echo "▸ インストール"
  if pgrep -x InputHub >/dev/null; then
    osascript -e 'tell application id "local.inputhub" to quit' >/dev/null 2>&1 || pkill -x InputHub || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x InputHub >/dev/null || break; sleep 0.3; done
  fi
  rm -rf "$INSTALL_DIR/InputHub.app"
  cp -R "$APP" "$INSTALL_DIR/InputHub.app"
  if [ "$#" -gt 0 ]; then
    open "$INSTALL_DIR/InputHub.app" --args "$@"
  else
    open "$INSTALL_DIR/InputHub.app"
  fi
  echo "✓ $INSTALL_DIR/InputHub.app を起動しました"
fi
