#!/usr/bin/env python3
"""Run real, sequential VideoToolbox conversions without browser or account access."""
import argparse
import json
from pathlib import Path
import subprocess
import time


PROJECT = Path(__file__).resolve().parents[2]
WORKSPACE = PROJECT.parent
FFMPEG = PROJECT / "Resources/tools/ffmpeg"
FFPROBE = PROJECT / "Resources/tools/ffprobe"
OUT = WORKSPACE / "work/hardware-conversion"
REPORT_PATH = OUT / "benchmark.json"


def capture(command):
    result = subprocess.run([str(x) for x in command], capture_output=True, text=True)
    return {"exit_code": result.returncode, "stdout": result.stdout.strip(), "stderr": result.stderr.strip()}


def probe(path):
    result = capture([FFPROBE, "-v", "error", "-show_streams", "-show_format", "-of", "json", path])
    return json.loads(result["stdout"]) if result["exit_code"] == 0 else result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--case", choices=["story-hardware", "story-cpu", "4k-hardware", "8k-hardware", "hdr-hardware", "all"], default="all")
    parser.add_argument("--story", type=Path, help="Optional local VP9 story; otherwise use the known local example when available, then the generated portrait fixture.")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    report = json.loads(REPORT_PATH.read_text()) if REPORT_PATH.exists() else {"cases": {}}
    report["machine"] = capture(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"])
    report["ffmpeg_version"] = capture([FFMPEG, "-version"])["stdout"].splitlines()[0]
    report["method"] = "Sequential wall-clock runs; VideoToolbox explicitly disallows software encoding. CPU comparison uses the previous libx264 fast CRF 18 two-thread profile; quality settings differ between encoders."
    real_story = WORKSPACE / "work/story-repair/original-vp9.mp4"
    story = args.story.resolve() if args.story else (real_story if real_story.exists() else OUT / "story-fixture.mp4")
    if not story.exists():
        subprocess.run(["/usr/bin/python3", str(Path(__file__).with_name("prepare.py")), "--case", "story"], check=True)
    report["story_source"] = {"path": str(story), "kind": "generated portrait fixture" if story.name == "story-fixture.mp4" else "existing local media supplied for the benchmark"}
    eightk = PROJECT / "Tests/UHD/fixtures/4320/source.mp4"
    fourk = PROJECT / "Tests/UHD/fixtures/2160/source.mp4"
    if not eightk.exists() or not fourk.exists():
        subprocess.run(["/usr/bin/python3", str(Path(__file__).with_name("prepare.py")), "--case", "native-uhd"], check=True)
        eightk = eightk if eightk.exists() else OUT / "8k-native-source.mp4"
        fourk = fourk if fourk.exists() else OUT / "4k-native-source.mp4"
    hdr = OUT / "hdr10-source.mp4"
    hardware = ["-allow_sw", "0", "-q:v", "80", "-prio_speed", "1", "-power_efficient", "0", "-realtime", "0"]
    cases = {
        "story-hardware": (story, ["-c:v", "h264_videotoolbox", *hardware, "-pix_fmt", "yuv420p", "-profile:v", "high", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]),
        "story-cpu": (story, ["-c:v", "libx264", "-preset", "fast", "-crf", "18", "-threads", "2", "-pix_fmt", "yuv420p", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]),
        "4k-hardware": (fourk, ["-c:v", "h264_videotoolbox", *hardware, "-pix_fmt", "yuv420p", "-tag:v", "avc1"]),
        "8k-hardware": (eightk, ["-c:v", "hevc_videotoolbox", *hardware, "-pix_fmt", "yuv420p", "-tag:v", "hvc1"]),
        "hdr-hardware": (hdr, ["-c:v", "hevc_videotoolbox", *hardware, "-pix_fmt", "p010le", "-profile:v", "main10", "-tag:v", "hvc1", "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc", "-color_range", "tv"]),
    }
    selected = list(cases) if args.case == "all" else [args.case]
    if "hdr-hardware" in selected and not hdr.exists():
        generation = capture([FFMPEG, "-hide_banner", "-y", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=5:duration=1", "-vf", "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=limited", "-c:v", "libx265", "-preset", "fast", "-crf", "18", "-threads", "2", "-x265-params", "pools=2:frame-threads=2:log-level=error:colorprim=9:transfer=16:colormatrix=9", "-tag:v", "hvc1", "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc", "-color_range", "tv", "-movflags", "+faststart+write_colr", hdr])
        if generation["exit_code"]:
            raise RuntimeError(generation)
    for name in selected:
        source, options = cases[name]
        destination = OUT / (name + ".mp4")
        command = [FFMPEG, "-hide_banner", "-y", "-i", source, "-map", "0:v:0", "-map", "0:a:0?", *options, "-fps_mode", "passthrough", "-c:a", "copy", "-metadata:s:v:0", "rotate=0", "-movflags", "+faststart+write_colr", "-progress", "pipe:1", "-nostats", destination]
        print("Starting " + name, flush=True)
        start = time.monotonic()
        with (OUT / (name + ".stdout.log")).open("w") as stdout, (OUT / (name + ".stderr.log")).open("w") as stderr:
            result = subprocess.run([str(x) for x in command], stdout=stdout, stderr=stderr)
        elapsed = time.monotonic() - start
        report["cases"][name] = {"command": [str(x) for x in command], "elapsed_seconds": round(elapsed, 3), "exit_code": result.returncode, "source": probe(source), "output": probe(destination) if result.returncode == 0 else None, "output_path": str(destination), "output_bytes": destination.stat().st_size if destination.exists() else 0, "hardware_required": "-allow_sw" in options and options[options.index("-allow_sw") + 1] == "0"}
        REPORT_PATH.write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps({"case": name, "exit_code": result.returncode, "elapsed_seconds": round(elapsed, 3), "output_bytes": report["cases"][name]["output_bytes"]}), flush=True)
    if all(name in report["cases"] and report["cases"][name]["exit_code"] == 0 for name in ["story-hardware", "story-cpu"]):
        report["story_speedup_vs_previous_cpu_profile"] = round(report["cases"]["story-cpu"]["elapsed_seconds"] / report["cases"]["story-hardware"]["elapsed_seconds"], 3)
        REPORT_PATH.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
