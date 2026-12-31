#!/bin/bash
# Runs the UI smoke test on a fresh simulator with sample photos and photo access. Needs a Mac (CI).
# Screenshots end up in $OUT/screenshots.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${RUNNER_TEMP:-/tmp}/ui"
BUNDLE_ID=com.longledev.swipetodelete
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
xcrun simctl privacy "$device" grant photos "$BUNDLE_ID"
# The first launch on a new simulator is slow enough to time out inside a test, so get it over with here.
xcrun simctl launch "$device" "$BUNDLE_ID"
xcrun simctl terminate "$device" "$BUNDLE_ID" || true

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
