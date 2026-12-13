#!/bin/bash
# Builds "CHM Viewer.app" with SwiftPM (no Xcode needed), signs it ad hoc for
# local use and, with --install, copies it to ~/Applications and registers the
# app and its Quick Look extension.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="CHM Viewer"
OUT="build/$APP_NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

swift build -c release --product ChmViewer
swift build -c release --product ChmPreview
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources" "$OUT/Contents/PlugIns/ChmPreview.appex/Contents/MacOS"
cp "$BIN/ChmViewer" "$OUT/Contents/MacOS/ChmViewer"
cp Support/App-Info.plist "$OUT/Contents/Info.plist"
cp Support/AppIcon.icns "$OUT/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$OUT/Contents/PkgInfo"

APPEX="$OUT/Contents/PlugIns/ChmPreview.appex"
cp "$BIN/ChmPreview" "$APPEX/Contents/MacOS/ChmPreview"
cp Support/Preview-Info.plist "$APPEX/Contents/Info.plist"

codesign --force --sign - --options runtime --entitlements Support/Preview.entitlements "$APPEX"
codesign --force --sign - --options runtime "$OUT"
codesign --verify --deep --strict "$OUT"
echo "Built $OUT"

if [[ "${1:-}" == "--install" ]]; then
    DEST="$HOME/Applications/$APP_NAME.app"
    mkdir -p "$HOME/Applications"
    pkill -x ChmViewer 2>/dev/null || true
    rm -rf "$DEST"
    cp -R "$OUT" "$DEST"
    "$LSREGISTER" -u "$PWD/$OUT" 2>/dev/null || true   # only the installed copy should handle .chm
    "$LSREGISTER" -f -R "$DEST"
    pluginkit -a "$DEST/Contents/PlugIns/ChmPreview.appex"
    qlmanage -r >/dev/null 2>&1 || true
    echo "Installed $DEST"
fi
