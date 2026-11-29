#!/usr/bin/env python3
"""Render the companion SVGs to widget-ready PNG frames (Android home-screen widgets cannot run Flutter).

Output: png/<state>-<accent>-<size>.png for sizes 96, 192 and 288, transparent, palette-quantised to stay small.
Needs: Pillow, and Microsoft Edge or Google Chrome (headless, transparent background).
Usage (from apps/lima): python assets/brand/companion/render_png.py
Run `node assets/brand/src/build.mjs` first when the art changed.
"""

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
OUT = HERE / "png"
SIZES = (96, 192, 288)
COLS = 6
BROWSERS = [
    os.environ.get("CHROME", ""),
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    "google-chrome",
    "chromium",
    "microsoft-edge",
]


def browser():
    for b in BROWSERS:
        if b and (Path(b).exists() or shutil.which(b)):
            return b
    sys.exit("No Edge or Chrome found (set CHROME=/path/to/browser).")


def render_sheet(exe, svgs, size, work):
    rows = (len(svgs) + COLS - 1) // COLS
    cells = "".join(
        f'<img src="{p.as_uri()}" width="{size}" height="{size}" style="position:absolute;left:{(i % COLS) * size}px;top:{(i // COLS) * size}px">'
        for i, p in enumerate(svgs)
    )
    page = work / f"sheet-{size}.html"
    page.write_text(f"<!doctype html><html><body style='margin:0;background:transparent'>{cells}</body></html>", encoding="utf-8")
    shot = work / f"sheet-{size}.png"
    subprocess.run(
        [
            exe,
            "--headless=new",
            "--disable-gpu",
            "--hide-scrollbars",
            "--allow-file-access-from-files",
            "--force-device-scale-factor=1",
            "--default-background-color=00000000",
            f"--user-data-dir={work / 'profile'}",
            f"--window-size={COLS * size},{rows * size}",
            f"--screenshot={shot}",
            page.as_uri(),
        ],
        check=True,
        capture_output=True,
    )
    return Image.open(shot).convert("RGBA")


def main():
    svgs = sorted(HERE.glob("*.svg"))
    if not svgs:
        sys.exit("No companion SVGs: run node assets/brand/src/build.mjs first.")
    OUT.mkdir(exist_ok=True)
    for old in OUT.glob("*.png"):
        old.unlink()
    exe = browser()
    total = 0
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for size in SIZES:
            sheet = render_sheet(exe, svgs, size, work)
            for i, svg in enumerate(svgs):
                x, y = (i % COLS) * size, (i // COLS) * size
                frame = sheet.crop((x, y, x + size, y + size))
                if frame.getbbox() is None:
                    sys.exit(f"{svg.name} rendered empty at {size}px")
                frame = frame.quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG)
                dest = OUT / f"{svg.stem}-{size}.png"
                frame.save(dest, optimize=True)
                total += dest.stat().st_size
    print(f"{len(svgs) * len(SIZES)} frames, {total} bytes")


if __name__ == "__main__":
    main()
