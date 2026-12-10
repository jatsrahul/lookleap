#!/bin/bash
# Runs the built app through its own end-to-end test on a machine with one
# display, no camera and nobody at the keyboard, and collects the evidence.
#
#   scripts/ci-autotest.sh <output folder>
#
# Needs build/LookLeap.app (scripts/build-app.sh makes it). Two things happen:
#
# 1. The scripted journey: the app treats the two halves of the display as two
#    displays, reads recorded footage in place of the camera, opens its control
#    panel, calibrates, plays the scenario and checks every cursor jump. Then
#    its second part, the eye features: it switches them on, calibrates again
#    with nine dots per display, replays two steps and plays the blink footage.
#    It leaves report.json, summary.txt and pictures of its own windows in the
#    output folder. The app ends the run itself after 165 seconds at the
#    latest; a watchdog stops it after 180.
# 2. A picture of the whole screen with the control panel open, as a user
#    would see it (screen-panel.jpg).
#
# The exit code is the app's from the scripted journey: 0 every judged step
# passed, 1 not, 2 it took too long (also when the watchdog had to stop it).
set -uo pipefail

if [ "$#" -lt 1 ]; then
    echo "usage: scripts/ci-autotest.sh <output folder>" >&2
    exit 64
fi

cd "$(dirname "$0")/.."
BINARY="build/LookLeap.app/Contents/MacOS/LookLeap"
CLIPS="Tests/LookLeapMacTests/Fixtures/clips"
BLINK="Tests/LookLeapMacTests/Fixtures/blink"
if [ ! -x "$BINARY" ]; then
    echo "error: $BINARY is missing. Run scripts/build-app.sh first." >&2
    exit 1
fi

mkdir -p "$1" || exit 1
OUT="$(cd "$1" && pwd)"

# A copy that is already running would fight this one over the cursor.
pkill -x LookLeap 2>/dev/null || true
sleep 1

# 1. The scripted journey.
"$BINARY" --test-layout split --replay "$CLIPS" --blink-clips "$BLINK" --autotest "$OUT" > "$OUT/autotest.log" 2>&1 &
APP=$!
LEFT=180
STOPPED=0
while kill -0 "$APP" 2>/dev/null; do
    if [ "$LEFT" -le 0 ]; then
        echo "watchdog: LookLeap was still running after 180 seconds and was stopped" | tee -a "$OUT/autotest.log"
        kill -9 "$APP" 2>/dev/null || true
        STOPPED=1
        break
    fi
    sleep 1
    LEFT=$((LEFT - 1))
done
wait "$APP" 2>/dev/null
CODE=$?
if [ "$STOPPED" = "1" ]; then
    CODE=2
fi

# 2. The control panel as a user sees it: the app opens it by itself, the
#    whole screen is photographed, the app is closed again.
"$BINARY" --show-panel > "$OUT/show-panel.log" 2>&1 &
PANEL=$!
sleep 6
screencapture -x -t jpg "$OUT/screen-panel.jpg" || echo "note: the screen could not be photographed"
kill "$PANEL" 2>/dev/null || true
wait "$PANEL" 2>/dev/null || true

echo "===== summary.txt"
if [ -f "$OUT/summary.txt" ]; then
    cat "$OUT/summary.txt"
else
    echo "The app wrote no summary. Its output:"
    tail -40 "$OUT/autotest.log"
fi
echo "===== exit code of the scripted journey: $CODE"
exit "$CODE"
