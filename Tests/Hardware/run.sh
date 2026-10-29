#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT=$(CDPATH= cd -- "$HERE/../.." && pwd)
WORK=$(CDPATH= cd -- "$PROJECT/.." && pwd)/work/hardware-conversion
mkdir -p "$WORK" /tmp/link-livre-hardware-swift-cache
if [ "${1:-}" != "--validate-only" ]; then
  /usr/bin/python3 "$HERE/benchmark.py" --case all
fi
/usr/bin/python3 "$HERE/prepare.py" --case all
/usr/bin/swiftc -swift-version 5 -O -module-cache-path /tmp/link-livre-hardware-swift-cache -framework AVFoundation \
  "$PROJECT/Sources/VideoCompatibility.swift" "$HERE/main.swift" -o "$WORK/hardware-tests"
"$WORK/hardware-tests" "$PROJECT" --helper-convert
"$WORK/hardware-tests" "$PROJECT"
