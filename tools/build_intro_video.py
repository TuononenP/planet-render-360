#!/usr/bin/env python3
"""Master assembler for the Planet Render 360 1080p60 introduction video.

Reads build/intro_video/timeline.json, composites smoked-glass lower-third badges
onto each clip (fade in at 0.8s, hold 4.2s, fade out 0.8s), joins all shots with
smooth 0.75s cross-dissolves (xfade), and muxes build/intro_video/audio/master_audio.m4a
into build/intro_video/planet-render-360-intro.mp4 (H.264 High, 1080p60, yuv420p, faststart).
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "build" / "intro_video"
CLIPS_DIR = OUT_DIR / "clips"
COMP_DIR = OUT_DIR / "comp"
OV_DIR = OUT_DIR / "overlays"
MASTER_AUDIO = OUT_DIR / "audio" / "master_audio.m4a"
FINAL_MP4 = OUT_DIR / "planet-render-360-intro.mp4"


def probe_video(path: Path) -> dict:
    out = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=width,height,r_frame_rate,nb_frames,duration",
            "-of",
            "json",
            str(path),
        ],
        text=True,
    )
    return json.loads(out)["streams"][0]


def composite_lower_thirds(shots: list[dict], fps: int, redo: bool = False) -> list[Path]:
    """Composite lower-third PNGs onto raw clips and normalize every clip to exact 60fps CFR."""
    COMP_DIR.mkdir(parents=True, exist_ok=True)
    out_paths: list[Path] = []
    for shot in shots:
        sid = shot["id"]
        src = CLIPS_DIR / f"{sid}.mp4"
        if not src.exists():
            raise FileNotFoundError(f"Missing raw shot clip: {src}")
        dst = COMP_DIR / f"{sid}.mp4"
        out_paths.append(dst)
        if not redo and dst.exists() and dst.stat().st_size > 10_000:
            continue

        dur = float(shot["duration_s"])
        ov = OV_DIR / f"{sid}.png"
        if ov.exists():
            # Fade in lower-third at 0.8s -> hold until min(6.0s, dur-1.6s) -> fade out 0.7s
            fade_out_t = min(6.2, max(3.6, dur - 1.6))
            fc = (
                f"[0:v]fps={fps},setpts=PTS-STARTPTS,trim=duration={dur:.4f}[base];"
                f"[1:v]format=rgba,fade=t=in:st=0.8:d=0.65:alpha=1,"
                f"fade=t=out:st={fade_out_t:.2f}:d=0.65:alpha=1[ov];"
                f"[base][ov]overlay=0:0:shortest=1,format=yuv420p[v]"
            )
            cmd = [
                "ffmpeg",
                "-y",
                "-v",
                "warning",
                "-i",
                str(src),
                "-loop",
                "1",
                "-t",
                f"{dur:.4f}",
                "-i",
                str(ov),
                "-filter_complex",
                fc,
                "-map",
                "[v]",
                "-r",
                str(fps),
                "-c:v",
                "h264_videotoolbox",
                "-b:v",
                "22M",
                "-pix_fmt",
                "yuv420p",
                str(dst),
            ]
        else:
            cmd = [
                "ffmpeg",
                "-y",
                "-v",
                "warning",
                "-i",
                str(src),
                "-vf",
                f"fps={fps},setpts=PTS-STARTPTS,trim=duration={dur:.4f},format=yuv420p",
                "-r",
                str(fps),
                "-c:v",
                "h264_videotoolbox",
                "-b:v",
                "22M",
                "-pix_fmt",
                "yuv420p",
                str(dst),
            ]
        print(f"[COMP] {sid} ({dur:.2f}s, overlay={ov.exists()})...", flush=True)
        subprocess.run(cmd, check=True)
    return out_paths


def assemble_master(shots: list[dict], comp_clips: list[Path], fps: int, xfade_s: float) -> None:
    """Join all composited clips with smooth xfade transitions and mux master stereo audio."""
    inputs: list[str] = []
    for clip in comp_clips:
        inputs += ["-i", str(clip)]
    audio_idx = len(comp_clips)
    inputs += ["-i", str(MASTER_AUDIO)]

    # Build chained xfade filtergraph with exact offsets matching timeline.json
    filters: list[str] = []
    for i in range(len(comp_clips)):
        filters.append(f"[{i}:v]settb=AVTB,fps={fps},format=yuv420p[v{i}]")

    cur_label = "[v0]"
    cur_dur = float(shots[0]["duration_s"])
    for i in range(1, len(comp_clips)):
        offset = max(0.0, cur_dur - xfade_s)
        next_label = f"[x{i}]"
        # Use smooth fade dissolves across acts for timeless Apple/documentary elegance
        filters.append(
            f"{cur_label}[v{i}]xfade=transition=fade:duration={xfade_s:.3f}:offset={offset:.4f}{next_label}"
        )
        cur_label = next_label
        cur_dur = offset + float(shots[i]["duration_s"])

    filter_graph = ";".join(filters)
    filter_script = OUT_DIR / "assemble_filter.txt"
    filter_script.write_text(";\n".join(filters) + "\n", encoding="utf-8")

    print(f"[MASTER] Assembling {len(comp_clips)} clips -> {FINAL_MP4} (target {cur_dur:.2f}s)...", flush=True)
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "warning",
            "-stats",
            *inputs,
            "-filter_complex",
            filter_graph,
            "-map",
            cur_label,
            "-map",
            f"{audio_idx}:a",
            "-r",
            str(fps),
            "-c:v",
            "libx264",
            "-profile:v",
            "high",
            "-level:v",
            "4.2",
            "-preset",
            "medium",
            "-crf",
            "17",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "copy",
            "-movflags",
            "+faststart",
            "-shortest",
            str(FINAL_MP4),
        ],
        check=True,
    )
    info = probe_video(FINAL_MP4)
    size_mb = FINAL_MP4.stat().st_size / (1024 * 1024)
    print(
        f"[MASTER DONE] {FINAL_MP4} ({size_mb:.1f} MB, {info['width']}x{info['height']} @ "
        f"{info['r_frame_rate']} fps, {float(info['duration']):.2f}s)",
        flush=True,
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--redo-comp", action="store_true")
    args = ap.parse_args()

    tl_path = OUT_DIR / "timeline.json"
    if not tl_path.exists():
        print("Missing timeline.json", file=sys.stderr)
        return 1
    meta = json.loads(tl_path.read_text(encoding="utf-8"))
    shots = meta["shots"]
    fps = int(meta["fps"])
    xfade_s = float(meta["xfade_s"])

    comp_clips = composite_lower_thirds(shots, fps, redo=args.redo_comp)
    assemble_master(shots, comp_clips, fps, xfade_s)
    return 0


if __name__ == "__main__":
    sys.exit(main())
