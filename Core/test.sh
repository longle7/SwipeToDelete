#!/bin/sh
# Runs the Core tests in Docker, so they work on a PC without a Mac. Vision code is skipped here; CI runs it on a Mac.
# Build output lives in a Docker volume, not in this (OneDrive-synced) folder.
cd "$(dirname "$0")" || exit 1
MSYS_NO_PATHCONV=1 exec docker run --rm \
  -v "$(pwd -W 2>/dev/null || pwd):/src:ro" -v swipetodelete-build:/build -w /src \
  swift:6.2 swift test --scratch-path /build "$@"
