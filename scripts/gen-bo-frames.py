#!/usr/bin/env python3
"""Animation frames of Bơ for LiMa's home-screen widget and floating bubble (RemoteViews cannot run Flutter).

Reads the companion SVG sources (apps/lima/assets/brand/companion/<state>-<accent>.svg, built by
assets/brand/src/build.mjs) WITHOUT changing them, makes per-frame variants (squash / stretch bob, sprout sway,
blink, arm wave, hop, sparkle twinkle), and renders them with headless Edge / Chrome like render_png.py.

Output (apps/lima/android/app/src/main/res/drawable-nodpi):
  bo_anim_<loop>_<i>_<accent>.png   loop = idle | wave | celebrate, i = 0..7, accent = sunrise | emerald
  bo_body_<accent>.png              idle Bơ without eyes (the bubble draws eyes that follow the drag)
Contact sheets for review: design/lima-widgets/bo-<loop>-<accent>.png
Usage (repo root): python scripts/gen-bo-frames.py   (needs Pillow + Edge or Chrome)
"""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "apps/lima/assets/brand/companion"
RES = ROOT / "apps/lima/android/app/src/main/res/drawable-nodpi"
SHEETS = ROOT / "design/lima-widgets"
SIZE = 240
ACCENTS = ("sunrise", "emerald")
sys.path.insert(0, str(SRC))
from render_png import browser  # noqa: E402  (same browser lookup as the PNG renderer)

PATH_RE = re.compile(r"<path [^>]*/>")
OPEN_EYES = "M44.4 68a4.6 6"
CLOSED_EYES = '<path d="M44 68q5 3.2 10 0M66 68q5 3.2 10 0" fill="none" stroke="#2A2238" stroke-width="3"/>'

# Frame = (sx, sy, dy, sway°, blink, arm°, deco opacity). Squash / stretch keep the feet on the ground (pivot 60,104).
IDLE = [
    (1.00, 1.00, 0, 0, False, 0, 1),
    (1.03, 0.97, 0, 3, False, 0, 1),
    (0.98, 1.03, -2, 5, False, 0, 1),
    (1.00, 1.00, -3, 2, False, 0, 1),
    (1.02, 0.98, -1, -2, False, 0, 1),
    (1.00, 1.00, 0, -3, True, 0, 1),
    (1.00, 1.00, 0, -4, False, 0, 1),
    (1.00, 1.00, 0, 0, False, 0, 1),
]
WAVE = [
    (1.00, 1.00, 0, 0, False, 0, 1),
    (1.02, 0.98, 0, 3, False, -14, 0.5),
    (0.99, 1.02, -2, 4, False, 10, 1),
    (1.00, 1.00, -2, 2, False, -14, 0.5),
    (1.00, 1.00, -1, 0, False, 10, 1),
    (1.00, 1.00, 0, -2, True, -8, 0.5),
    (1.00, 1.00, 0, -3, False, 6, 1),
    (1.00, 1.00, 0, 0, False, 0, 1),
]
CELEBRATE = [
    (1.00, 1.00, 0, 0, False, 0, 1),
    (1.06, 0.92, 0, -3, False, 6, 0.4),
    (0.95, 1.06, -8, 6, False, -10, 1),
    (0.97, 1.04, -11, 8, False, -14, 0.4),
    (1.00, 1.00, -6, 3, False, -6, 1),
    (1.07, 0.93, 0, -4, False, 6, 0.4),
    (1.00, 1.00, -2, -2, False, 0, 1),
    (1.00, 1.00, 0, 0, False, 0, 1),
]
LOOPS = {"idle": ("idle", IDLE), "wave": ("wave", WAVE), "celebrate": ("celebrate", CELEBRATE)}


def split(svg):
    head = svg[: svg.index("<path")]
    paths = PATH_RE.findall(svg)
    return head, paths


def kind(p, eyes_seen):
    if 'url(#' in p and '-g1)' in p or '-g2)' in p:
        return "leaf"
    if '-g3)' in p:
        return "arm_l"
    if '-g4)' in p:
        return "arm_r"
    if f'd="{OPEN_EYES}' in p or (p.endswith('fill="#FFFFFF"/>') and ('M48.9' in p or 'M70.9' in p)):
        return "eyes"
    return "deco" if eyes_seen else "body"


def variant(svg, f, eyes=True):
    sx, sy, dy, sway, blink, arm, deco = f
    head, paths = split(svg)
    out, leaves, eyes_seen, blinked = [], [], False, False
    for p in paths:
        k = kind(p, eyes_seen)
        if k == "eyes" or 'stroke-width="3"' in p and "q5" in p and not eyes_seen and "M44" in p:
            eyes_seen = True
            if not eyes:
                continue
            if blink and f'd="{OPEN_EYES}' in p:
                if not blinked:
                    out.append(CLOSED_EYES)
                    blinked = True
                continue
            if blink and 'fill="#FFFFFF"' in p:
                continue
            out.append(p)
        elif k == "leaf":
            leaves.append(p)
            if len(leaves) == 2:
                out.append(f'<g transform="rotate({sway} 60 37)">{"".join(leaves)}</g>')
        elif k == "arm_r":
            out.append(f'<g transform="rotate({arm} 92 62)">{p}</g>')
        elif k == "arm_l":
            out.append(f'<g transform="rotate({-arm * 0.5} 28 62)">{p}</g>')
        elif k == "deco":
            out.append(f'<g opacity="{deco}">{p}</g>')
        else:
            out.append(p)
    body = "".join(out)
    t = f"translate(0 {dy}) translate(60 104) scale({sx} {sy}) translate(-60 -104)"
    return f'{head}<g transform="{t}">{body}</g></svg>'


def render(exe, svgs, work):
    cols = 8
    rows = (len(svgs) + cols - 1) // cols
    files = []
    for i, s in enumerate(svgs):
        f = work / f"f{i}.svg"
        f.write_text(s, encoding="utf-8")
        files.append(f)
    cells = "".join(
        f'<img src="{p.as_uri()}" width="{SIZE}" height="{SIZE}" style="position:absolute;left:{(i % cols) * SIZE}px;top:{(i // cols) * SIZE}px">'
        for i, p in enumerate(files)
    )
    page = work / "sheet.html"
    page.write_text(f"<!doctype html><html><body style='margin:0;background:transparent'>{cells}</body></html>", encoding="utf-8")
    shot = work / "sheet.png"
    subprocess.run(
        [exe, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--allow-file-access-from-files",
         "--force-device-scale-factor=1", "--default-background-color=00000000", f"--user-data-dir={work / 'profile'}",
         f"--window-size={cols * SIZE},{rows * SIZE}", f"--screenshot={shot}", page.as_uri()],
        check=True, capture_output=True,
    )
    sheet = Image.open(shot).convert("RGBA")
    frames = []
    for i in range(len(svgs)):
        x, y = (i % cols) * SIZE, (i // cols) * SIZE
        fr = sheet.crop((x, y, x + SIZE, y + SIZE))
        if fr.getbbox() is None:
            sys.exit(f"frame {i} rendered empty")
        frames.append(fr)
    return frames


def save(img, dest):
    img.quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG).save(dest, optimize=True)


def contact(frames, title, dest):
    pad, lab = 16, 36
    w = len(frames) * (SIZE // 2 + pad) + pad
    h = SIZE // 2 + lab + pad * 2
    sheet = Image.new("RGBA", (w, h), (255, 253, 249, 255))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("C:/Windows/Fonts/segoeuib.ttf", 18)
        small = ImageFont.truetype("C:/Windows/Fonts/segoeui.ttf", 13)
    except OSError:
        font = small = ImageFont.load_default()
    d.text((pad, 8), title, fill=(42, 31, 51), font=font)
    for i, fr in enumerate(frames):
        x = pad + i * (SIZE // 2 + pad)
        sheet.alpha_composite(fr.resize((SIZE // 2, SIZE // 2), Image.LANCZOS), (x, lab))
        d.text((x + SIZE // 4 - 4, lab + SIZE // 2 + 2), str(i), fill=(122, 110, 133), font=small)
    sheet.convert("RGB").save(dest, optimize=True)


def main():
    exe = browser()
    RES.mkdir(parents=True, exist_ok=True)
    SHEETS.mkdir(parents=True, exist_ok=True)
    total = 0
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for accent in ACCENTS:
            svgs, names = [], []
            for loop, (state, frames) in LOOPS.items():
                src = (SRC / f"{state}-{accent}.svg").read_text(encoding="utf-8")
                for i, f in enumerate(frames):
                    svgs.append(variant(src, f))
                    names.append((loop, i))
            idle = (SRC / f"idle-{accent}.svg").read_text(encoding="utf-8")
            svgs.append(variant(idle, IDLE[0], eyes=False))
            names.append(("body", 0))
            out = render(exe, svgs, work)
            by_loop = {}
            for (loop, i), img in zip(names, out):
                dest = RES / (f"bo_body_{accent}.png" if loop == "body" else f"bo_anim_{loop}_{i}_{accent}.png")
                save(img, dest)
                total += dest.stat().st_size
                by_loop.setdefault(loop, []).append(img)
            for loop, imgs in by_loop.items():
                if loop != "body":
                    contact(imgs, f"Bơ - {loop} - {accent} (8 khung, 220 ms mỗi khung)", SHEETS / f"bo-{loop}-{accent}.png")
    print(f"frames written, {total} bytes")


if __name__ == "__main__":
    main()
