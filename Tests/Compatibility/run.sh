#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT=$(CDPATH= cd -- "$HERE/../.." && pwd)
mkdir -p "$HERE/out" /tmp/link-livre-compatibility-swift-cache
/usr/bin/python3 "$HERE/generate-fixtures.py"
/usr/bin/swiftc -swift-version 5 -O -module-cache-path /tmp/link-livre-compatibility-swift-cache -framework AppKit -framework Combine -framework AVFoundation \
  "$PROJECT/Sources/GooglePhotosAlbum.swift" "$PROJECT/Sources/Models.swift" "$PROJECT/Sources/MediaQuality.swift" "$PROJECT/Sources/VideoCompatibility.swift" "$PROJECT/Sources/DownloadManager.swift" "$HERE/main.swift" \
  -o "$HERE/out/compatibility-tests"
"$HERE/out/compatibility-tests" "$PROJECT"
