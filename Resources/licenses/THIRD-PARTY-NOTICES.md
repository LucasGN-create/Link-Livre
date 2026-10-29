# Bundled download tools

Link Livre launches the following independent, unmodified command-line programs.
They are stored in `Contents/Resources/tools` in the app and require no package
manager or additional installation. Their original authors retain all rights.
Upstream binary and archive hashes are recorded in `tool-versions.json`.

## yt-dlp 2026.08.19

- Authors: the yt-dlp contributors.
- Source license: Unlicense, included as `yt-dlp-UNLICENSE.txt`.
- The bundled official `yt-dlp_macos` executable combines Python and other
  dependencies; upstream identifies the combined executable as GPL-3.0-or-later.
  See `GPL-3.0.txt` and the full upstream `yt-dlp-THIRD_PARTY_LICENSES.txt`.
- Download: https://github.com/yt-dlp/yt-dlp/releases/download/2026.08.19/yt-dlp_macos
- Release and source: https://github.com/yt-dlp/yt-dlp/releases/tag/2026.08.19
- Source archive: https://github.com/yt-dlp/yt-dlp/archive/refs/tags/2026.08.19.tar.gz
- Reproducible build workflow: https://github.com/yt-dlp/yt-dlp/tree/2026.08.19/.github/workflows
- Publisher checksums: https://github.com/yt-dlp/yt-dlp/releases/download/2026.08.19/SHA2-256SUMS
- The upstream third-party notice lists the original projects and source
  availability contact `maintainers@yt-dlp.org`.

## FFmpeg and FFprobe 9.0, Apple Silicon static build

- Copyright FFmpeg developers and the authors of the statically linked libraries.
- Distributor: OSXExperts.NET, https://www.osxexperts.net/
- Download FFmpeg: https://www.osxexperts.net/ffmpeg9arm.zip
- Download FFprobe: https://www.osxexperts.net/ffprobe9arm.zip
- License as reported by the exact bundled executables: GPL-2.0-or-later.
  Full text is included as `GPL-2.0.txt`; the exact runtime notice and build
  configuration are in `ffmpeg-license-output.txt` and `ffmpeg-build.txt`.
- FFmpeg 9.0 source: https://github.com/FFmpeg/FFmpeg/tree/n9.0
- Source archive: https://ffmpeg.org/releases/ffmpeg-9.0.tar.xz
- Distributor's build instructions and checksums: https://www.osxexperts.net/
- Distributor's own build-script license: `osxexperts-license.html`.

The distributor's page links an older FFmpeg branch and does not identify exact
revisions of its external libraries. The source link above therefore identifies
the FFmpeg version printed by the binary. Do not treat this package as a
reproducible build of FFmpeg and all of its libraries from source.

The exact configure flags enable the following external libraries; sources and
license notices are available at their original projects:

| Library | Original project |
| --- | --- |
| libvmaf | https://github.com/Netflix/vmaf |
| OpenJPEG | https://github.com/uclouvain/openjpeg |
| Opus | https://opus-codec.org/ |
| LAME | https://lame.sourceforge.io/ |
| x264 | https://code.videolan.org/videolan/x264 |
| x265 | https://bitbucket.org/multicoreware/x265_git/ |
| VVenC | https://github.com/fraunhoferhhi/vvenc |
| libvpx | https://chromium.googlesource.com/webm/libvpx/ |
| libwebp | https://chromium.googlesource.com/webm/libwebp/ |
| libass | https://github.com/libass/libass |
| FreeType | https://freetype.org/ |
| Fontconfig | https://gitlab.freedesktop.org/fontconfig/fontconfig |
| Theora / Vorbis | https://xiph.org/downloads/ |
| Snappy | https://github.com/google/snappy |
| libaom | https://aomedia.googlesource.com/aom/ |
| vid.stab | https://github.com/georgmartius/vid.stab |
| zimg | https://github.com/sekrit-twc/zimg |
| SVT-AV1 | https://gitlab.com/AOMediaCodec/SVT-AV1 |
| HarfBuzz | https://github.com/harfbuzz/harfbuzz |
| Kvazaar | https://github.com/ultravideo/kvazaar |

## Deno 2.9.7

- Copyright 2018–2026 the Deno authors.
- MIT license included as `deno-MIT.txt`.
- Download: https://github.com/denoland/deno/releases/download/v2.9.7/deno-aarch64-apple-darwin.zip
- Publisher checksum: https://github.com/denoland/deno/releases/download/v2.9.7/deno-aarch64-apple-darwin.zip.sha256sum
- Source: https://github.com/denoland/deno/tree/v2.9.7
- Source archive: https://github.com/denoland/deno/archive/refs/tags/v2.9.7.tar.gz
- Build instructions: https://github.com/denoland/deno/blob/v2.9.7/.github/CONTRIBUTING.md
- Rust dependencies are pinned in the included upstream `deno-Cargo.lock`.
- Deno includes third-party components under their respective licenses, including
  V8 (BSD), TypeScript (Apache-2.0), and Rust dependencies. Their source and notices
  are accessible from the pinned source tree and lockfile above.

All bundled tools are supplied without warranty under their respective licenses.
