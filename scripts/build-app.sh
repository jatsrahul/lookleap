#!/bin/bash
# Builds LookLeap.app in ./build from source. Needs only the Swift toolchain
# that comes with Xcode or with the Xcode Command Line Tools.
#
#   scripts/build-app.sh              build for this Mac's processor
#   UNIVERSAL=1 scripts/build-app.sh  build for Apple silicon and Intel (needs full Xcode)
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

# Ad-hoc signature: required on Apple silicon, and it lets the updater detect a damaged download.
codesign --force --sign - --identifier com.jatsrahul.lookleap "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP (version $VERSION, build $BUILD)"
