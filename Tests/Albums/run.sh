#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT=$(CDPATH= cd -- "$HERE/../.." && pwd)
mkdir -p "$HERE/out" "$PROJECT/module-cache"
/usr/bin/swiftc -swift-version 5 -O -module-cache-path "$PROJECT/module-cache" -framework AppKit -framework Combine -framework AVFoundation \
 "$PROJECT/Sources/Models.swift" "$PROJECT/Sources/MediaQuality.swift" "$PROJECT/Sources/VideoCompatibility.swift" "$PROJECT/Sources/GooglePhotosAlbum.swift" "$PROJECT/Sources/DownloadManager.swift" "$HERE/main.swift" -o "$HERE/out/album-tests"
"$HERE/out/album-tests" "$PROJECT"
