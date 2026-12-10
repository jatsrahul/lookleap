#!/bin/bash
# Removes LookLeap. Add --purge to also delete its settings and calibration.
set -euo pipefail

osascript -e 'tell application id "com.jatsrahul.lookleap" to quit' >/dev/null 2>&1 || true
pkill -x LookLeap >/dev/null 2>&1 || true
rm -rf "/Applications/LookLeap.app" "$HOME/Applications/LookLeap.app"
tccutil reset Camera com.jatsrahul.lookleap >/dev/null 2>&1 || true
tccutil reset Accessibility com.jatsrahul.lookleap >/dev/null 2>&1 || true
if [ "${1:-}" = "--purge" ]; then
    "$(dirname "$0")/scripts/local-signing.sh" remove >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/Application Support/LookLeap"
    defaults delete com.jatsrahul.lookleap >/dev/null 2>&1 || true
    echo "LookLeap and its settings were removed."
else
    echo "LookLeap was removed. Its settings are kept in ~/Library/Application Support/LookLeap (use --purge to delete them)."
fi
