#!/usr/bin/env python3
"""Create tiny native-resolution VP9 fixtures to exercise the app's actual profiles."""
import argparse
from pathlib import Path
import subprocess

project = Path(__file__).resolve().parents[2]
ffmpeg = project / "Resources/tools/ffmpeg"
out = project.parent / "work/hardware-conversion"
out.mkdir(parents=True, exist_ok=True)
parser = argparse.ArgumentParser()
parser.add_argument("--case", choices=["story", "native-uhd", "4k", "8k", "hdr", "static-hdr", "all"], default="all")
args = parser.parse_args()
for name, height, width in [("4k", 2160, 3840), ("8k", 4320, 7680)]:
    existing = project / f"Tests/UHD/fixtures/{height}/source.mp4"
    native = out / (name + "-native-source.mp4")
    if args.case in ["native-uhd", "all", name] and not existing.exists() and not native.exists():
        subprocess.run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "lavfi", "-i", f"testsrc2=size={width}x{height}:rate=1:duration=2", "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=2", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "28", "-threads", "1", "-pix_fmt", "yuv420p", "-level:v", "6.2" if name == "8k" else "5.2", "-c:a", "aac", "-shortest", str(native)], check=True)
selected = ["story", "4k", "8k", "hdr", "static-hdr"] if args.case == "all" else ([] if args.case == "native-uhd" else [args.case])
for name in selected:
    if name == "story":
        target = out / "story-fixture.mp4"
        if not target.exists():
            subprocess.run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "lavfi", "-i", "testsrc2=size=1080x1920:rate=8:duration=1", "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=1", "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-threads", "2", "-crf", "35", "-b:v", "0", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(target)], check=True)
        continue
    if name == "static-hdr":
        static = out / "hdr-static-source.mp4"
        target = out / "hdr-static-vp9.mkv"
        if not static.exists():
            params = "pools=2:frame-threads=2:log-level=error:colorprim=9:transfer=16:colormatrix=9:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400:hdr10=1"
            subprocess.run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-y", "-i", str(out / "hdr10-source.mp4"), "-c:v", "libx265", "-preset", "fast", "-threads", "2", "-x265-params", params, "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1", str(static)], check=True)
        if not target.exists():
            subprocess.run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-y", "-i", str(static), "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-threads", "2", "-pix_fmt", "yuv420p10le", "-b:v", "0", "-crf", "35", str(target)], check=True)
        continue
    target = out / (name + "-vp9.mp4")
    if target.exists():
        continue
    source = out / "hdr10-source.mp4" if name == "hdr" else project / ("Tests/UHD/fixtures/" + ("2160" if name == "4k" else "4320") + "/source.mp4")
    if not source.exists() and name in ["4k", "8k"]:
        source = out / (name + "-native-source.mp4")
    command = [str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", str(source), "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-threads", "2", "-row-mt", "1", "-crf", "35", "-b:v", "0", "-pix_fmt", "yuv420p10le" if name == "hdr" else "yuv420p", "-c:a", "copy", str(target)]
    subprocess.run(command, check=True)
    print(target, flush=True)
