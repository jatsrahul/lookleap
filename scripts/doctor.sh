#!/bin/bash
# Prints a health report for the installed LookLeap: displays, cursor, vision,
# cameras and permissions. Nothing is changed and nothing is sent anywhere.
set -euo pipefail
for APP in "/Applications/LookLeap.app" "$HOME/Applications/LookLeap.app" "$(dirname "$0")/../build/LookLeap.app"; do
    if [ -x "$APP/Contents/MacOS/LookLeap" ]; then
        exec "$APP/Contents/MacOS/LookLeap" --selftest
    fi
done
echo "LookLeap is not installed. Run ./install.sh first." >&2
exit 1
