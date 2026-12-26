#!/bin/bash
# Local build. By default it makes "Open Comic Preview.app": a separate app with
# its own settings and caches, so it can run beside the installed Open Comic and
# never touches the real library. On first launch it copies the installed app's
# library list and reading positions (read-only).
#
#   ./build_app.sh                 preview build
#   SHIPPING_ID=1 ./build_app.sh   ad-hoc build with the shipping identity
#   DRIVER=1 ./build_app.sh        preview build with the UI test driver compiled in
#
# For a signed, notarized release use build_production.sh.
set -euo pipefail
PKG="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
VERSION="$(cat "$PKG/VERSION")"
FLAGS=(); BUILD_DIR="$PKG/.build"
if [ "${DRIVER:-}" = "1" ]; then FLAGS=(-Xswiftc -DOC_DRIVER); BUILD_DIR="$PKG/.build/driver"; fi

if [ "${SHIPPING_ID:-}" = "1" ]; then
    NAME="Open Comic"; ID="com.opencomic.open-comic"; APP="$PKG/OpenComic.app"
elif [ "${DRIVER:-}" = "1" ]; then
    NAME="Open Comic Driver"; ID="com.opencomic.${DRIVER_ID:-driver}"; APP="$PKG/build/OpenComicDriver.app"
else
    NAME="Open Comic Preview"; ID="com.opencomic.preview"; APP="$PKG/build/Open Comic Preview.app"
fi

cd "$PKG"
swift build -c release --scratch-path "$BUILD_DIR" ${FLAGS[@]+"${FLAGS[@]}"}
BIN="$(swift build -c release --scratch-path "$BUILD_DIR" ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path)/DC"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp "$BIN" "$APP/Contents/MacOS/DC"
cp "$PKG/Sources/DC/Shaders.metal" "$APP/Contents/Resources/"
cp "$PKG/AppBundle/DC.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$PKG/AppBundle/Resources/bin/unar" "$PKG/AppBundle/Resources/bin/lsar" "$APP/Contents/Resources/bin/"
sed "s/__VERSION__/$VERSION/g" "$PKG/AppBundle/Info.plist" > "$APP/Contents/Info.plist"
if [ "$ID" != "com.opencomic.open-comic" ]; then
    PB=/usr/libexec/PlistBuddy; PL="$APP/Contents/Info.plist"
    $PB -c "Set :CFBundleIdentifier $ID" -c "Set :CFBundleName $NAME" -c "Set :CFBundleDisplayName $NAME" "$PL"
    # A preview must never become the default app for comics, or redeclare the types.
    $PB -c "Delete :CFBundleDocumentTypes" -c "Delete :UTExportedTypeDeclarations" -c "Delete :CFBundleIconName" "$PL"
fi
codesign --force --sign - "$APP/Contents/Resources/bin/unar" "$APP/Contents/Resources/bin/lsar" 2>/dev/null
codesign --force --sign - "$APP" 2>/dev/null
echo "Built: $APP"
