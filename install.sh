#!/bin/bash
# Builds LookLeap from this folder and installs it.
#
#   ./install.sh
#
# It needs macOS 13 or later and Apple's free developer tools. If those are
# missing, the script says how to get them.
set -euo pipefail
cd "$(dirname "$0")"

say() { printf '\n==> %s\n' "$*"; }

if [ "$(uname -s)" != "Darwin" ]; then
    echo "LookLeap for Mac can only be built on a Mac. See docs/PRD-windows.md for the Windows plan." >&2
    exit 1
fi
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$MAJOR" -lt 13 ]; then
    echo "LookLeap needs macOS 13 (Ventura) or later. This Mac runs $(sw_vers -productVersion)." >&2
    exit 1
fi
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
    echo "Apple's developer tools are not installed. Run this, wait for it to finish, then run ./install.sh again:" >&2
    echo "    xcode-select --install" >&2
    exit 1
fi

say "Building LookLeap $(tr -d '[:space:]' < VERSION) (about a minute the first time)"
LOCAL_SIGN=1 scripts/build-app.sh

if [ -w /Applications ]; then
    DEST="/Applications"
else
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
fi

say "Installing to $DEST"
osascript -e 'tell application id "com.jatsrahul.lookleap" to quit' >/dev/null 2>&1 || true
pkill -x LookLeap >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST/LookLeap.app"
cp -R build/LookLeap.app "$DEST/LookLeap.app"
xattr -dr com.apple.quarantine "$DEST/LookLeap.app" >/dev/null 2>&1 || true

say "Starting LookLeap"
open "$DEST/LookLeap.app"

cat <<'DONE'

LookLeap is running: look for the eye icon at the right of the menu bar.

  1. Click the eye and choose Calibrate (it asks for the camera the first time).
  2. Look at each dot. About ten seconds per display.
  3. Look at another display. The cursor follows.

Turn it on and off from the eye menu or with Control-Option-Command-G.
LookLeap is signed with an identity made on this Mac, so macOS should keep its
camera permission when you update. If a permission ever shows as allowed but
does not work, open the eye panel and choose "Reset and ask again".
DONE
