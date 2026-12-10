#!/bin/bash
# Builds LookLeap.app in ./build from source. Needs only the Swift toolchain
# that comes with Xcode or with the Xcode Command Line Tools.
#
#   scripts/build-app.sh              build for this Mac's processor
#   UNIVERSAL=1 scripts/build-app.sh  build for Apple silicon and Intel (needs full Xcode)
#   LOCAL_SIGN=1 scripts/build-app.sh sign with this Mac's own identity (see scripts/local-signing.sh)
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
APP="build/LookLeap.app"

if [ "${UNIVERSAL:-0}" = "1" ]; then
    swift build -c release --arch arm64 --arch x86_64 --product LookLeap
    BINARY=".build/apple/Products/Release/LookLeap"
else
    swift build -c release --product LookLeap
    BINARY="$(swift build -c release --show-bin-path)/LookLeap"
fi
[ -x "$BINARY" ] || { echo "error: the build produced no executable at $BINARY" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/LookLeap"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# The icon: one PNG turned into the sizes macOS wants. A failure here only costs the icon.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
if {
    for SIZE in 16 32 128 256 512; do
        sips -z "$SIZE" "$SIZE" Resources/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
        sips -z "$((SIZE * 2))" "$((SIZE * 2))" Resources/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
} 2>/dev/null; then
    :
else
    echo "note: the app icon could not be made; continuing without it"
fi
rm -rf "$ICONSET"

# Sign. With LOCAL_SIGN=1 (what install.sh uses) the app is signed with an
# identity that belongs to this Mac alone, so macOS keeps LookLeap's permissions
# across updates. Otherwise, or if that fails, an ad hoc signature: enough to
# run, and enough for the updater to detect a damaged download.
SIGNED=""
if [ "${LOCAL_SIGN:-0}" = "1" ]; then
    if scripts/local-signing.sh sign "$APP" 2>/dev/null; then
        SIGNED="this Mac's own LookLeap identity"
    else
        echo "note: could not sign with a local identity; using an ad hoc signature instead"
    fi
fi
if [ -z "$SIGNED" ]; then
    codesign --force --sign - --identifier com.jatsrahul.lookleap "$APP"
    SIGNED="an ad hoc signature"
fi
codesign --verify --deep --strict "$APP"
echo "Signed with $SIGNED"

echo "Built $APP (version $VERSION, build $BUILD)"
