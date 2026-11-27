#!/usr/bin/env python3
"""Render Planet Render 360 design-system title cards (intro & outro @ 1080p60)
and translucent smoked-glass lower-third badges (1920x1080 RGBA PNGs).

Strictly follows UiTheme tokens:
  - Sky 000 ground:   #06090f
  - Ink / Ink muted:  #edf1f6 / #a4aebd
  - Glacier accent:   #8cc8ff
  - Smoked glass:     rgba(11, 16, 25, 0.76) + 1px rgba(237, 241, 246, 0.16) border
  - Typography:       Instrument Sans Semibold + IBM Plex Mono tabular
"""

from __future__ import annotations

import json
import math
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "build" / "intro_video"
OV_DIR = OUT_DIR / "overlays"
CLIPS_DIR = OUT_DIR / "clips"

WIDTH = 1920
HEIGHT = 1080
FPS = 60

FONT_SANS = ROOT / "assets" / "fonts" / "InstrumentSans-Variable.ttf"
FONT_MONO = ROOT / "assets" / "fonts" / "IBMPlexMono-Regular.ttf"
FONT_MONO_MED = ROOT / "assets" / "fonts" / "IBMPlexMono-Medium.ttf"
SPLASH_PNG = ROOT / "assets" / "brand" / "pr360-splash.png"

SKY_000 = (6, 9, 15)
INK = (237, 241, 246)
MUTED = (164, 174, 189)
GLACIER = (140, 200, 255)
AMBER = (240, 176, 106)
GLASS_BG = (11, 16, 25, 198)
GLASS_EDGE = (237, 241, 246, 44)


def load_font(path: Path, size: int, weight: int | None = None) -> ImageFont.FreeTypeFont:
    font = ImageFont.truetype(str(path), size=size)
    if weight is not None:
        try:
            font.set_variation_by_axes([weight])
        except Exception:
            pass
    return font


def make_sky_backdrop() -> Image.Image:
    """Deep Night #06090f ground with subtle Horizon radial glow & fine starfield."""
    yy, xx = np.mgrid[0:HEIGHT, 0:WIDTH].astype(np.float32)
    nx = (xx - WIDTH * 0.5) / (WIDTH * 0.55)
    ny = (yy - HEIGHT * 0.62) / (HEIGHT * 0.55)
    r = np.sqrt(nx * nx + ny * ny)
    horizon_glow = np.exp(-r * r * 1.9)
    upper_glow = np.exp(-(((xx - WIDTH * 0.5) / (WIDTH * 0.7)) ** 2 + ((yy - HEIGHT * 0.35) / (HEIGHT * 0.45)) ** 2) * 2.4)

    img = np.zeros((HEIGHT, WIDTH, 3), dtype=np.float32)
    img[:, :, 0] = SKY_000[0] + horizon_glow * 18.0 + upper_glow * 10.0
    img[:, :, 1] = SKY_000[1] + horizon_glow * 30.0 + upper_glow * 18.0
    img[:, :, 2] = SKY_000[2] + horizon_glow * 56.0 + upper_glow * 34.0

    # Subtle pinpoint stars
    rng = np.random.default_rng(360)
    for _ in range(180):
        sx = int(rng.integers(20, WIDTH - 20))
        sy = int(rng.integers(20, int(HEIGHT * 0.75)))
        b = float(rng.uniform(0.25, 0.75))
        img[sy, sx, 0] = min(255.0, img[sy, sx, 0] + 190 * b)
        img[sy, sx, 1] = min(255.0, img[sy, sx, 1] + 205 * b)
        img[sy, sx, 2] = min(255.0, img[sy, sx, 2] + 235 * b)

    return Image.fromarray(np.clip(img, 0, 255).astype(np.uint8), mode="RGB")


def render_brand_card(shot: dict, out_mp4: Path, is_outro: bool) -> None:
    """Render animated 1080p60 intro or outro title card straight to H.264 MP4."""
    frames = int(shot["frames"])
    backdrop = make_sky_backdrop()

    # Foreground transparent layer containing brand mark + typography
    fg = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    draw = ImageDraw.Draw(fg)

    # Center brand lockup from pr360-splash.png (remove #06090f solid bg cleanly via luminance alpha)
    if SPLASH_PNG.exists():
        sp = Image.open(SPLASH_PNG).convert("RGBA")
        arr = np.array(sp, dtype=np.float32)
        dist = np.sqrt(
            (arr[:, :, 0] - SKY_000[0]) ** 2
            + (arr[:, :, 1] - SKY_000[1]) ** 2
            + (arr[:, :, 2] - SKY_000[2]) ** 2
        )
        alpha = np.clip((dist - 4.0) / 18.0, 0.0, 1.0) * 255.0
        arr[:, :, 3] = alpha
        logo = Image.fromarray(arr.astype(np.uint8), mode="RGBA")
        bbox = logo.getbbox()
        if bbox:
            logo = logo.crop(bbox)
        target_h = 300 if not is_outro else 260
        scale = target_h / max(logo.height, 1)
        logo = logo.resize((int(logo.width * scale), target_h), Image.Resampling.LANCZOS)
        lx = (WIDTH - logo.width) // 2
        ly = 235 if not is_outro else 200
        fg.alpha_composite(logo, (lx, ly))
        text_y = ly + logo.height + 54
    else:
        text_y = 420

    f_sub = load_font(FONT_SANS, 34, weight=500)
    f_meta = load_font(FONT_MONO_MED, 21)
    f_pill = load_font(FONT_MONO, 19)

    sub_text = shot["subtitle"]
    sb = draw.textbbox((0, 0), sub_text, font=f_sub)
    sw = sb[2] - sb[0]
    draw.text(((WIDTH - sw) // 2, text_y), sub_text, font=f_sub, fill=(*INK, 240))

    # Thin Glacier accent rule
    rule_w = 92
    rule_y = text_y + 68
    draw.rounded_rectangle(
        [(WIDTH - rule_w) // 2, rule_y, (WIDTH + rule_w) // 2, rule_y + 3],
        radius=2,
        fill=(*GLACIER, 210),
    )

    if is_outro:
        pills = ["Free Public Data", "True-Metre 3D", "200+ Capitals", "Offline Ready", "macOS · iOS · Android"]
        gap = 16
        pad_x = 22
        pad_y = 12
        widths = []
        for p in pills:
            b = draw.textbbox((0, 0), p, font=f_pill)
            widths.append((b[2] - b[0]) + pad_x * 2)
        total_w = sum(widths) + gap * (len(pills) - 1)
        cx = (WIDTH - total_w) // 2
        py = rule_y + 42
        for p, pw in zip(pills, widths):
            draw.rounded_rectangle(
                [cx, py, cx + pw, py + 46],
                radius=23,
                fill=GLASS_BG,
                outline=GLASS_EDGE,
                width=1,
            )
            tb = draw.textbbox((0, 0), p, font=f_pill)
            tw = tb[2] - tb[0]
            th = tb[3] - tb[1]
            draw.text((cx + (pw - tw) // 2, py + (46 - th) // 2 - 2), p, font=f_pill, fill=(*MUTED, 245))
            cx += pw + gap
    else:
        eyebrow = "ANY POINT ON EARTH  ·  ON-DEVICE 3D  ·  60 FPS ULTRA"
        eb = draw.textbbox((0, 0), eyebrow, font=f_meta)
        ew = eb[2] - eb[0]
        draw.text(((WIDTH - ew) // 2, rule_y + 34), eyebrow, font=f_meta, fill=(*GLACIER, 215))

    # Encode animated 1080p60 MP4 (subtle gentle scale/drift + smooth fade in/out)
    out_mp4.parent.mkdir(parents=True, exist_ok=True)
    bg_arr = np.array(backdrop, dtype=np.float32)
    fg_arr = np.array(fg, dtype=np.float32)

    cmd = [
        "ffmpeg",
        "-y",
        "-v",
        "warning",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        f"{WIDTH}x{HEIGHT}",
        "-r",
        str(FPS),
        "-i",
        "-",
        "-c:v",
        "libx264",
        "-preset",
        "fast",
        "-crf",
        "14",
        "-pix_fmt",
        "yuv420p",
        str(out_mp4),
    ]
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    assert proc.stdin is not None
    for f in range(frames):
        t = f / FPS
        dur = frames / FPS
        # Smooth fade-in (1.4s) and outro fade-to-black (1.6s on outro only)
        alpha_in = min(1.0, max(0.0, (t - 0.25) / 1.35))
        alpha_in = alpha_in * alpha_in * (3.0 - 2.0 * alpha_in)
        alpha_out = 1.0
        if is_outro and t > dur - 1.8:
            x = max(0.0, (dur - t) / 1.8)
            alpha_out = x * x * (3.0 - 2.0 * x)
        # Subtle breathing horizon pulse
        pulse = 0.94 + 0.06 * math.sin(t * 0.9)
        a = (fg_arr[:, :, 3:4] / 255.0) * (alpha_in * alpha_out)
        comp = bg_arr * pulse * (1.0 - a) + fg_arr[:, :, :3] * a
        if is_outro and alpha_out < 1.0:
            comp *= alpha_out
        proc.stdin.write(np.clip(comp, 0, 255).astype(np.uint8).tobytes())
    proc.stdin.close()
    rc = proc.wait()
    if rc != 0:
        raise RuntimeError(f"ffmpeg failed rendering {out_mp4} (rc={rc})")
    print(f"[CARD] Wrote {out_mp4} ({frames} frames)", flush=True)


def render_lower_third(shot: dict, out_png: Path) -> None:
    """Render a minimal smoked-glass Planet Render 360 lower-third pill (bottom-left)."""
    img = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    f_title = load_font(FONT_SANS, 30, weight=600)
    f_sub = load_font(FONT_MONO_MED, 17)
    f_coords = load_font(FONT_MONO, 16)

    title = shot["title"]
    subtitle = shot["subtitle"]
    coords = shot.get("coords", "")

    tb = draw.textbbox((0, 0), title, font=f_title)
    sb = draw.textbbox((0, 0), subtitle, font=f_sub)
    cb = draw.textbbox((0, 0), coords, font=f_coords) if coords else (0, 0, 0, 0)

    content_w = max(tb[2] - tb[0], sb[2] - sb[0], cb[2] - cb[0])
    pad_l = 30
    pad_r = 30
    pad_t = 20
    pad_b = 20
    box_w = content_w + pad_l + pad_r + 14
    box_h = 116 if coords else 88

    x0 = 64
    y0 = HEIGHT - 64 - box_h
    x1 = x0 + box_w
    y1 = y0 + box_h

    # Soft drop shadow
    shadow = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    sdraw = ImageDraw.Draw(shadow)
    sdraw.rounded_rectangle([x0, y0 + 8, x1, y1 + 8], radius=18, fill=(0, 0, 0, 125))
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=14))
    img.alpha_composite(shadow)

    # Smoked glass card + 1px lit edge
    draw.rounded_rectangle([x0, y0, x1, y1], radius=18, fill=GLASS_BG, outline=GLASS_EDGE, width=1)

    # Vertical Glacier accent bar on left
    draw.rounded_rectangle([x0 + 16, y0 + 18, x0 + 20, y1 - 18], radius=2, fill=(*GLACIER, 235))

    tx = x0 + 34
    draw.text((tx, y0 + pad_t - 4), title, font=f_title, fill=(*INK, 252))
    draw.text((tx, y0 + pad_t + 36), subtitle, font=f_sub, fill=(*GLACIER, 235))
    if coords:
        draw.text((tx, y0 + pad_t + 63), coords, font=f_coords, fill=(*MUTED, 230))

    out_png.parent.mkdir(parents=True, exist_ok=True)
    img.save(out_png)


def main() -> int:
    tl_path = OUT_DIR / "timeline.json"
    if not tl_path.exists():
        print("Missing timeline.json — run tools/intro_video_audio.py first", file=sys.stderr)
        return 1
    meta = json.loads(tl_path.read_text(encoding="utf-8"))
    OV_DIR.mkdir(parents=True, exist_ok=True)
    CLIPS_DIR.mkdir(parents=True, exist_ok=True)

    for shot in meta["shots"]:
        sid = shot["id"]
        kind = shot["kind"]
        if kind == "card_intro":
            render_brand_card(shot, CLIPS_DIR / f"{sid}.mp4", is_outro=False)
        elif kind == "card_outro":
            render_brand_card(shot, CLIPS_DIR / f"{sid}.mp4", is_outro=True)
        elif kind == "drone":
            # Skip lower-third on globe & drone_ui (real app UI already displays place, coords & panels)
            render_lower_third(shot, OV_DIR / f"{sid}.png")
    print("[OVERLAYS] Done.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
