#!/usr/bin/env python3
"""Local media regressions for native macOS playback; no account or remote file."""
import json
import pathlib
import subprocess

root = pathlib.Path(__file__).resolve().parent
project = root.parents[1]
fixtures = root / "fixtures"
fixtures.mkdir(exist_ok=True)
tools = project / "Resources/tools"

def encode(name, arguments):
    path = fixtures / name
    if not path.exists():
        subprocess.run([str(tools / "ffmpeg"), "-hide_banner", "-loglevel", "error", "-nostdin", "-y", *arguments, str(path)], check=True)
    return path

portrait = encode("portrait-vp9-opus.mp4", [
    "-f", "lavfi", "-i", "testsrc2=size=1080x1920:rate=8:duration=1",
    "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=1",
    "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-threads", "2", "-crf", "35", "-b:v", "0",
    "-pix_fmt", "yuv420p", "-c:a", "libopus", "-b:a", "96k", "-shortest",
])
h264 = encode("native-h264-aac.mp4", [
    "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=8:duration=1",
    "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=1",
    "-c:v", "libx264", "-preset", "ultrafast", "-threads", "1", "-crf", "22", "-pix_fmt", "yuv420p",
    "-c:a", "aac", "-b:a", "96k", "-shortest", "-movflags", "+faststart",
])
hevc = encode("native-hevc-hev1.mp4", [
    "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=8:duration=1",
    "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
    "-c:v", "libx265", "-preset", "ultrafast", "-threads", "1", "-x265-params", "pools=1:frame-threads=1:log-level=error",
    "-crf", "24", "-tag:v", "hev1", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k", "-shortest",
])
rotated = encode("rotated-vp9-opus.mp4", [
    "-display_rotation:v:0", "90", "-i", str(portrait), "-map", "0", "-c", "copy",
])
metadata = []
for path in [portrait, rotated, h264, hevc]:
    info = json.loads(subprocess.check_output([str(tools / "ffprobe"), "-v", "error", "-show_streams", "-show_format", "-of", "json", str(path)]))
    metadata.append({"filename": path.name, "streams": info["streams"], "duration": info["format"].get("duration")})
(fixtures / "sources.json").write_text(json.dumps(metadata, indent=2))
print(fixtures)
