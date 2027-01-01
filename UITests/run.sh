#!/bin/bash
# Runs the UI smoke tests on a fresh simulator with sample photos and videos. Needs a Mac (CI). The tests allow photo
# access themselves: `simctl privacy grant` has no effect here.
# Screenshots end up in $OUT/screenshots.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${RUNNER_TEMP:-/tmp}/ui"
rm -rf "$OUT" && mkdir -p "$OUT"

# Build first, then start the simulator: a new one keeps every core busy for minutes, and doing both at once took 13
# minutes instead of 9. The iOS version makes no difference (26.2, 26.4 and 26.5 were timed).
xcodebuild build-for-testing -quiet -project SwipeToDelete.xcodeproj -scheme SwipeToDelete \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$OUT/build" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO

device=$(xcrun simctl create smoke "iPhone 17")
trap 'xcrun simctl delete "$device"' EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device"
xcrun simctl addmedia "$device" UITests/Fixtures/*
xcrun simctl install "$device" "$OUT/build/Build/Products/Debug-iphonesimulator/SwipeToDelete.app"
# A new simulator goes on working for minutes after it says it has started, and tests time out meanwhile.
for _ in $(seq 40); do
  idle=$(top -l 2 -n 0 -s 2 | awk '/CPU usage/ { idle = int($7) } END { print idle }')
  echo "CPU idle: $idle%"
  [ "$idle" -ge 60 ] && break
  sleep 3
done
# What the simulator made of each sample, which the tests depend on: ZKIND 1 is a video, ZKINDSUBTYPE 10 a screenshot.
sqlite3 -readonly -header "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Media/PhotoData/Photos.sqlite" \
  "select ZFILENAME, ZKIND, ZKINDSUBTYPE, datetime(ZDATECREATED + 978307200, 'unixepoch') as created from ZASSET" \
  || echo "Couldn't read the simulator's photo database"

status=0
xcodebuild test-without-building -project SwipeToDelete.xcodeproj -scheme SwipeToDelete -destination "id=$device" \
  -derivedDataPath "$OUT/build" -parallel-testing-enabled NO -resultBundlePath "$OUT/result.xcresult" || status=$?

# Attachments come out with random file names; the manifest has the real ones.
xcrun xcresulttool export attachments --path "$OUT/result.xcresult" --output-path "$OUT/screenshots" || true
python3 - "$OUT/screenshots" <<'PY' || true
import json, pathlib, sys
folder = pathlib.Path(sys.argv[1])
for test in json.loads((folder / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0] + pathlib.Path(a["exportedFileName"]).suffix
        (folder / a["exportedFileName"]).rename(folder / name)
PY
exit $status
