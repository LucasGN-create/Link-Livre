#!/usr/bin/env python3
"""Generate native UHD assets locally; no remote media or browser session is used."""
import json
import pathlib
import subprocess
import sys

project = pathlib.Path(__file__).resolve().parents[2]
root = pathlib.Path(__file__).resolve().parent / "fixtures"
root.mkdir(exist_ok=True)
ffmpeg = project / "Resources/tools/ffmpeg"
ffprobe = project / "Resources/tools/ffprobe"
tiers = [(1920, 1080, 1500000), (3840, 2160, 8000000), (7680, 4320, 24000000)]
manifest = ["#EXTM3U", "#EXT-X-VERSION:3"]
metadata = []
for width, height, bandwidth in tiers:
    directory = root / str(height)
    directory.mkdir(exist_ok=True)
    media = directory / "source.mp4"
    if not media.exists():
        subprocess.run([
            str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
            "-f", "lavfi", "-i", f"testsrc2=size={width}x{height}:rate=1:duration=2",
            "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000:duration=2",
            "-c:v", "libx264", "-preset", "ultrafast", "-crf", "28", "-threads", "1",
            "-pix_fmt", "yuv420p", "-g", "2", "-keyint_min", "2", "-sc_threshold", "0",
            "-level:v", "6.2" if height == 4320 else "5.2" if height == 2160 else "4.2",
            "-c:a", "aac", "-b:a", "128k", "-shortest", str(media)
        ], check=True)
    subprocess.run([
        str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", str(media),
        "-map", "0", "-c", "copy", "-f", "hls", "-hls_time", "2", "-hls_list_size", "0",
        "-hls_playlist_type", "vod", "-hls_segment_filename", str(directory / "segment-%03d.ts"),
        str(directory / "index.m3u8")
    ], check=True)
    probe = json.loads(subprocess.check_output([
        str(ffprobe), "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height,nb_frames,extradata",
        "-show_data", "-of", "json", str(media)
    ]))
    video = next(s for s in probe["streams"] if s["codec_type"] == "video")
    assert (video["width"], video["height"]) == (width, height)
    assert any(s["codec_type"] == "audio" for s in probe["streams"])
    avcc_hex = video["extradata"].splitlines()[1].split(": ", 1)[1].split("  ", 1)[0]
    codec = "avc1." + bytes.fromhex(avcc_hex)[1:4].hex()
    for stream in probe["streams"]:
        stream.pop("extradata", None)
    metadata.append({"width": width, "height": height, "bandwidth": bandwidth,
                     "path": str(media), "streams": probe["streams"]})
    manifest.extend([
        f'#EXT-X-STREAM-INF:BANDWIDTH={bandwidth},AVERAGE-BANDWIDTH={bandwidth},RESOLUTION={width}x{height},FRAME-RATE=1.000,CODECS="{codec},mp4a.40.2"',
        f"{height}/index.m3u8"
    ])
(root / "master.m3u8").write_text("\n".join(manifest) + "\n")
(root / "master-4k.m3u8").write_text("\n".join(manifest[:-2]) + "\n")
(root / "sources.json").write_text(json.dumps(metadata, indent=2))
print(root)
