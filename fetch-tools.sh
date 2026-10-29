#!/bin/bash
# Build-time only. End users do not need this script or any package manager.
set -euo pipefail
TASK_DIR="$(cd "$(dirname "$0")" && pwd)"
TOOLS_DIR="$TASK_DIR/Resources/tools"
LICENSES_DIR="$TASK_DIR/Resources/licenses"
TEMP_DIR="$(mktemp -d "$TASK_DIR/.fetch-tools.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
mkdir -p "$TOOLS_DIR" "$LICENSES_DIR"

fetch() {
  curl --fail --location --silent --show-error --retry 3 --connect-timeout 20 --max-time 600 "$1" -o "$2"
}
verify() {
  local actual
  actual="$(shasum -a 256 "$1" | awk '{print $1}')"
  if [[ "$actual" != "$2" ]]; then
    printf 'Checksum mismatch: %s\n' "$1" >&2
    exit 1
  fi
}

# Official yt-dlp release; standalone universal Mach-O including Python.
fetch 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.08.19/yt-dlp_macos' "$TEMP_DIR/yt-dlp"
verify "$TEMP_DIR/yt-dlp" '0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202'
fetch 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.08.19/SHA2-256SUMS' "$LICENSES_DIR/yt-dlp-SHA2-256SUMS"
install -m 755 "$TEMP_DIR/yt-dlp" "$TOOLS_DIR/yt-dlp"

# OSXExperts' static Apple Silicon builds. Archive and extracted binary are pinned.
fetch 'https://www.osxexperts.net/ffmpeg9arm.zip' "$TEMP_DIR/ffmpeg.zip"
verify "$TEMP_DIR/ffmpeg.zip" 'd0c06c5c68ce48af3143b262f7a9118a7c9f67de1e237fcc24ffb14df9c67af9'
unzip -q -j "$TEMP_DIR/ffmpeg.zip" ffmpeg -d "$TEMP_DIR"
verify "$TEMP_DIR/ffmpeg" '591260c945d0eef150e3bf82b0ef988bd36a9cecc18ff05d6679617159f0a95e'
install -m 755 "$TEMP_DIR/ffmpeg" "$TOOLS_DIR/ffmpeg"
fetch 'https://www.osxexperts.net/ffprobe9arm.zip' "$TEMP_DIR/ffprobe.zip"
verify "$TEMP_DIR/ffprobe.zip" '0c94fbdd8917022f28115eca512196cf4648732bc9e5db9ec8896c7e519d02aa'
unzip -q -j "$TEMP_DIR/ffprobe.zip" ffprobe -d "$TEMP_DIR"
verify "$TEMP_DIR/ffprobe" 'e11c17e8200b3ee4c4c186d245e2b4053f01d56957336c1817fca0b997469106'
install -m 755 "$TEMP_DIR/ffprobe" "$TOOLS_DIR/ffprobe"

# Official Deno arm64 runtime, used by yt-dlp's bundled JavaScript challenge solver.
fetch 'https://github.com/denoland/deno/releases/download/v2.9.7/deno-aarch64-apple-darwin.zip' "$TEMP_DIR/deno.zip"
verify "$TEMP_DIR/deno.zip" '5cd46d6268f6f78f5d88bdc7159d20bd44cdaa4b3303474839f87ec6fe7ae25c'
fetch 'https://github.com/denoland/deno/releases/download/v2.9.7/deno-aarch64-apple-darwin.zip.sha256sum' "$LICENSES_DIR/deno-archive.sha256sum"
unzip -q -j "$TEMP_DIR/deno.zip" deno -d "$TEMP_DIR"
verify "$TEMP_DIR/deno" 'b73737579d5a84c160e3316487594783fa5c15f4e13252a6a07050b755317f1a'
install -m 755 "$TEMP_DIR/deno" "$TOOLS_DIR/deno"

fetch 'https://raw.githubusercontent.com/yt-dlp/yt-dlp/2026.08.19/LICENSE' "$LICENSES_DIR/yt-dlp-UNLICENSE.txt"
fetch 'https://raw.githubusercontent.com/yt-dlp/yt-dlp/2026.08.19/THIRD_PARTY_LICENSES.txt' "$LICENSES_DIR/yt-dlp-THIRD_PARTY_LICENSES.txt"
fetch 'https://raw.githubusercontent.com/denoland/deno/v2.9.7/LICENSE.md' "$LICENSES_DIR/deno-MIT.txt"
fetch 'https://raw.githubusercontent.com/FFmpeg/FFmpeg/n9.0/COPYING.GPLv2' "$LICENSES_DIR/GPL-2.0.txt"
fetch 'https://raw.githubusercontent.com/FFmpeg/FFmpeg/n9.0/COPYING.GPLv3' "$LICENSES_DIR/GPL-3.0.txt"
"$TOOLS_DIR/ffmpeg" -L > "$LICENSES_DIR/ffmpeg-license-output.txt" 2>&1
"$TOOLS_DIR/ffmpeg" -version > "$LICENSES_DIR/ffmpeg-build.txt" 2>&1
printf 'Bundled tools ready.\n'
