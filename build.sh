#!/bin/bash
# Builds Chamomile.app with SwiftPM (no Xcode needed), signs it ad hoc for
# local use and, with --install, copies it to ~/Applications and registers the
# app and its Quick Look extension.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Chamomile"
OUT="build/$APP_NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

swift build -c release --product Chamomile
swift build -c release --product ChmPreview
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources" "$OUT/Contents/PlugIns/ChmPreview.appex/Contents/MacOS"
cp "$BIN/Chamomile" "$OUT/Contents/MacOS/Chamomile"
cp Support/App-Info.plist "$OUT/Contents/Info.plist"
cp Support/AppIcon.icns "$OUT/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$OUT/Contents/PkgInfo"

APPEX="$OUT/Contents/PlugIns/ChmPreview.appex"
cp "$BIN/ChmPreview" "$APPEX/Contents/MacOS/ChmPreview"
cp Support/Preview-Info.plist "$APPEX/Contents/Info.plist"

# SwiftPM records the deployment target as the SDK version, which makes AppKit
# run the app in legacy-appearance mode. Stamp the real SDK version instead.
SDK_VERSION="$(xcrun --show-sdk-version)"
for bin in "$OUT/Contents/MacOS/Chamomile" "$APPEX/Contents/MacOS/ChmPreview"; do
    vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$bin" "$bin"
done

codesign --force --sign - --options runtime --entitlements Support/Preview.entitlements "$APPEX"
codesign --force --sign - --options runtime "$OUT"
codesign --verify --deep --strict "$OUT"
echo "Built $OUT"

if [[ "${1:-}" == "--install" ]]; then
    DEST="$HOME/Applications/$APP_NAME.app"
    mkdir -p "$HOME/Applications"
    pkill -x Chamomile 2>/dev/null || true
    rm -rf "$DEST"
    cp -R "$OUT" "$DEST"
    "$LSREGISTER" -u "$PWD/$OUT" 2>/dev/null || true   # only the installed copy should handle .chm
    "$LSREGISTER" -f -R "$DEST"
    pluginkit -a "$DEST/Contents/PlugIns/ChmPreview.appex"
    qlmanage -r >/dev/null 2>&1 || true
    echo "Installed $DEST"
fi
