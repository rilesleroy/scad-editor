#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

BUNDLE="${ZCAD_BUNDLE:-app.zcad.editor}"
APP="$OUT/ios-simulator/ZCAD.app"
LOG="$OUT/ios-simulator/log.txt"
SHOT="$OUT/ios-simulator/screenshot.png"

DEVICE="$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if version:
        for device in devices:
            if device["name"].startswith("iPhone"):
                found.append((int(version[1]), int(version[2]), device["name"], device["udid"]))
print(max(found)[3] if found else "")
')"
if [ -z "$DEVICE" ]; then
	echo "no iPhone simulator is available" >&2
	exit 1
fi
xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b
trap 'xcrun simctl shutdown "$DEVICE" || true' EXIT
xcrun simctl install "$DEVICE" "$APP"
rm -f "$LOG"
touch "$LOG"
xcrun simctl launch --console-pty --terminate-running-process "$DEVICE" "$BUNDLE" >"$LOG" 2>&1 </dev/null &
PID=$!

report() {
	echo "$1" >&2
	cat "$LOG" >&2
	xcrun simctl io "$DEVICE" screenshot "$SHOT" || true
	find "$HOME/Library/Logs/DiagnosticReports" -name 'ZCAD*' -mmin -10 -exec cat {} + 2>/dev/null | head -c 20000 >&2 || true
	exit 1
}

for _ in $(seq 60); do
	kill -0 "$PID" 2>/dev/null || report "the app stopped before its first frame"
	if grep -q "first frame" "$LOG"; then
		break
	fi
	sleep 1
done
grep -q "first frame" "$LOG" || report "the app drew no frame in 60 seconds"
sleep 5
kill -0 "$PID" 2>/dev/null || report "the app stopped after its first frame"
xcrun simctl io "$DEVICE" screenshot "$SHOT"
python3 "$ROOT/scripts/picture.py" "$SHOT" || report "the screenshot does not show the program"
cat "$LOG"
xcrun simctl terminate "$DEVICE" "$BUNDLE"
