#!/usr/bin/env python3
"""Widget-picker preview PNGs for LiMa's home-screen widgets (android:previewImage, the fallback for launchers before
Android 12; Android 12+ draws android:previewLayout = the real layout with its sample texts).

Drawn the way MoMa's wg_preview_*.png were: Pillow + Segoe UI, the same sample data as res/values/lima_widget_strings.xml
and the same structure as res/layout/widget_*.xml (sizes in dp x SCALE). Bơ uses the rendered companion frames.

Output: apps/lima/android/app/src/main/res/drawable-nodpi/lima_w_preview_<name>.png (+ a dark-mode copy of each and a
4x2 Bơ under design/lima-widgets/ for review).
Usage (repo root): python scripts/gen-lima-widget-previews.py   (needs Pillow; run scripts/gen-bo-frames.py first)
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "apps/lima/android/app/src/main/res/drawable-nodpi"
SHEETS = ROOT / "design/lima-widgets"
S = 3  # px per dp
FONT = "C:/Windows/Fonts/segoeui.ttf"
BOLD = "C:/Windows/Fonts/segoeuib.ttf"

LIGHT = dict(bg="#FFFDF9", border="#F3E6DC", ink="#2A1F33", muted="#7A6E85", soft="#FFEDE6", track="#F6E4DA", check="#2FA37A", check_soft="#E3F5EC")
DARK = dict(bg="#1E1726", border="#342842", ink="#F6F0FA", muted="#B4A9BF", soft="#3A2B45", track="#3A2B45", check="#5FD3A6", check_soft="#1F3A33")
SUN = [(0xFF, 0xC2, 0x4B), (0xFF, 0x7A, 0x6B), (0xFF, 0x4F, 0xA0)]
FACES = ["#F28B82", "#F6AE7B", "#F9D27A", "#A8D98A", "#7FD1AE"]


def font(sp, bold=False):
    return ImageFont.truetype(BOLD if bold else FONT, int(sp * S))


def sunrise(w, h):
    g = Image.new("RGBA", (w, h))
    px = g.load()
    for x in range(w):
        t = x / max(1, w - 1)
        a, b, u = (SUN[0], SUN[1], t * 2) if t < 0.5 else (SUN[1], SUN[2], (t - 0.5) * 2)
        c = tuple(int(a[i] + (b[i] - a[i]) * u) for i in range(3)) + (255,)
        for y in range(h):
            px[x, y] = c
    return g


def paste_shape(img, box, radius, fill_img=None, fill=None, ellipse=False):
    x0, y0, x1, y1 = [int(v) for v in box]
    w, h = x1 - x0, y1 - y0
    m = Image.new("L", (w * 4, h * 4), 0)
    d = ImageDraw.Draw(m)
    if ellipse:
        d.ellipse([0, 0, w * 4 - 1, h * 4 - 1], fill=255)
    else:
        d.rounded_rectangle([0, 0, w * 4 - 1, h * 4 - 1], radius=radius * 4, fill=255)
    m = m.resize((w, h), Image.LANCZOS)
    src = fill_img.resize((w, h)) if fill_img is not None else Image.new("RGBA", (w, h), fill)
    img.paste(src, (x0, y0), m)


class Card:
    def __init__(self, wdp, hdp, pal):
        self.p = pal
        self.img = Image.new("RGBA", (wdp * S, hdp * S), (0, 0, 0, 0))
        paste_shape(self.img, (0, 0, wdp * S, hdp * S), 24 * S, fill=pal["border"])
        paste_shape(self.img, (S, S, wdp * S - S, hdp * S - S), 23 * S, fill=pal["bg"])
        self.d = ImageDraw.Draw(self.img)

    def text(self, x, y, s, sp, color="ink", bold=False, anchor="la", maxw=None):
        """Draws [s]; with [maxw] (dp) it wraps on words (2 lines max), never cuts with "…" (owner's rule)."""
        f = font(sp, bold)
        lines = [s]
        if maxw and self.d.textlength(s, font=f) > maxw * S:
            words, lines = s.split(), [""]
            for w in words:
                t = (lines[-1] + " " + w).strip()
                if self.d.textlength(t, font=f) <= maxw * S or not lines[-1]:
                    lines[-1] = t
                else:
                    lines.append(w)
        lh = sp * 1.3
        if anchor == "mm" and len(lines) > 1:
            y -= lh * (len(lines) - 1) / 2
        for i, l in enumerate(lines[:2]):
            self.d.text((x * S, (y + i * lh) * S), l, fill=self.p.get(color, color), font=f, anchor=anchor)

    def dot(self, x, y):
        paste_shape(self.img, (x * S, y * S, (x + 8) * S, (y + 8) * S), 0, fill_img=sunrise(8 * S, 8 * S), ellipse=True)

    def pill(self, x, y, w, h, label, primary):
        box = (x * S, y * S, (x + w) * S, (y + h) * S)
        if primary:
            paste_shape(self.img, box, 18 * S, fill_img=sunrise(w * S, h * S))
        else:
            paste_shape(self.img, box, 18 * S, fill=self.p["soft"])
        self.text(x + w / 2, y + h / 2, label, 14 if h >= 34 else 13, "#FFFFFF" if primary else "ink", True, "mm", maxw=w - 12)

    def circle(self, x, y, size, sun=True, fill=None):
        box = (x * S, y * S, (x + size) * S, (y + size) * S)
        if sun:
            paste_shape(self.img, box, 0, fill_img=sunrise(size * S, size * S), ellipse=True)
        else:
            paste_shape(self.img, box, 0, fill=fill, ellipse=True)

    def bo(self, x, y, size, name):
        b = Image.open(RES / f"{name}.png").convert("RGBA").resize((size * S, size * S), Image.LANCZOS)
        self.img.alpha_composite(b, (int(x * S), int(y * S)))

    def save(self, name, dark=False):
        if dark:
            self.img.save(SHEETS / f"preview-{name}-dark.png", optimize=True)
        else:
            self.img.save(RES / f"lima_w_preview_{name}.png", optimize=True)
            self.img.save(SHEETS / f"preview-{name}.png", optimize=True)


def plus(c, cx, cy, r, color="#FFFFFF"):
    w = max(2, int(2 * S))
    c.d.line([((cx - r) * S, cy * S), ((cx + r) * S, cy * S)], fill=color, width=w)
    c.d.line([(cx * S, (cy - r) * S), (cx * S, (cy + r) * S)], fill=color, width=w)


def tick(c, cx, cy, color):
    pts = [((cx - 5) * S, cy * S), ((cx - 1.5) * S, (cy + 3.5) * S), ((cx + 5.5) * S, (cy - 4) * S)]
    c.d.line(pts, fill=color, width=int(2.2 * S), joint="curve")


def next_widget(p):
    c = Card(250, 130, p)
    c.dot(16, 21)
    c.text(30, 17, "Tiếp theo", 12, "muted", True)
    c.text(16, 38, "Họp nhóm dự án", 17, "ink", True)
    c.text(16, 62, "09:00 - 10:00", 14, "muted")
    c.pill(16, 80, 88, 36, "Xong", True)
    c.pill(112, 80, 122, 36, "Dời 15 phút", False)
    return c


def today_widget(p):
    c = Card(320, 140, p)
    cx, cy, r = 54, 70, 38
    box = [(cx - r) * S, (cy - r) * S, (cx + r) * S, (cy + r) * S]
    c.d.ellipse(box, outline=p["track"], width=int(8 * S))
    # Progress arc 60%, sunrise colours along the sweep.
    steps = 60
    for i in range(steps):
        a0 = -90 + i * 216 / steps
        t = i / steps
        a, b, u = (SUN[0], SUN[1], t * 2) if t < 0.5 else (SUN[1], SUN[2], (t - 0.5) * 2)
        col = tuple(int(a[k] + (b[k] - a[k]) * u) for k in range(3))
        c.d.arc(box, a0, a0 + 216 / steps + 1, fill=col, width=int(8 * S))
    c.text(cx, cy, "60%", 17, "ink", True, "mm")
    x = 108
    c.text(x, 22, "Hôm nay", 12, "muted", True)
    c.text(x, 38, "3/5 việc đã xong", 15, "ink", True)
    for i, (t, b) in enumerate([("09:00", "Họp nhóm dự án"), ("12:00", "Ăn trưa"), ("17:30", "Chạy bộ")]):
        y = 64 + i * 20
        c.text(x, y, t, 13, "ink", True)
        c.text(x + 46, y, b, 13, "ink", maxw=150)
    return c


def habits_widget(p):
    c = Card(230, 230, p)
    c.dot(16, 21)
    c.text(30, 17, "Thói quen", 12, "muted", True)
    c.text(214, 17, "2/4 xong", 12, "muted", anchor="ra")
    rows = [("Uống nước", "6/8", False), ("Đọc sách", "1/1", True), ("Thiền", "0/1", False), ("Đi bộ", "1/1", True)]
    for i, (n, k, done) in enumerate(rows):
        y = 44 + i * 44
        c.text(16, y + 16, n, 14, "ink", anchor="lm")
        c.text(172, y + 16, k, 13, "muted", anchor="rm")
        if done:
            c.circle(182, y, 32, sun=False, fill=p["check_soft"])
            tick(c, 198, y + 16, p["check"])
        else:
            c.circle(182, y, 32)
            plus(c, 198, y + 16, 6)
    return c


def quicklog_widget(p):
    c = Card(320, 64, p)
    c.bo(8, 12, 40, "bo_idle_sunrise")
    paste_shape(c.img, (54 * S, 12 * S, 264 * S, 52 * S), 20 * S, fill=p["soft"])
    pen = [(68 * S, 38 * S), (78 * S, 28 * S)]
    c.d.line(pen, fill=p["muted"], width=int(3 * S))
    c.text(88, 32, "Nhập việc bạn vừa làm", 14, "muted", anchor="lm")
    c.circle(272, 12, 40)
    mx, my = 292, 30
    c.d.rounded_rectangle([(mx - 4) * S, (my - 9) * S, (mx + 4) * S, (my + 3) * S], radius=4 * S, fill="#FFFFFF")
    c.d.arc([(mx - 7) * S, (my - 5) * S, (mx + 7) * S, (my + 7) * S], 0, 180, fill="#FFFFFF", width=int(2 * S))
    c.d.line([(mx * S, (my + 7) * S), (mx * S, (my + 11) * S)], fill="#FFFFFF", width=int(2 * S))
    return c


def face(c, x, y, i):
    size = 30
    c.circle(x, y, size, sun=False, fill=FACES[i])
    ink = "#2A1F33"
    u = size / 24
    for ex in (8.5, 15.5):
        c.d.ellipse([(x + (ex - 1.3) * u) * S, (y + (8.7) * u) * S, (x + (ex + 1.3) * u) * S, (y + 11.3 * u) * S], fill=ink)
    w = int(1.6 * u * S)
    mouth = {
        0: [(7.5, 17.6), (12, 14.2), (16.5, 17.6)],
        1: [(8, 16.8), (12, 15.4), (16, 16.8)],
        2: [(8, 15.6), (16, 15.6)],
        3: [(8, 14.6), (12, 16.8), (16, 14.6)],
    }
    if i == 4:
        c.d.chord([(x + 7.5 * u) * S, (y + 10.5 * u) * S, (x + 16.5 * u) * S, (y + 19.5 * u) * S], 0, 180, fill=ink)
    else:
        c.d.line([((x + a * u) * S, (y + b * u) * S) for a, b in mouth[i]], fill=ink, width=w, joint="curve")


def mood_widget(p):
    c = Card(320, 72, p)
    labels = ["Tệ", "Buồn", "Ổn", "Vui", "Tuyệt"]
    cw = (320 - 20) / 5
    for i, l in enumerate(labels):
        cx = 10 + cw * i + cw / 2
        face(c, cx - 15, 12, i)
        c.text(cx, 46, l, 11, "ink", True, "ma")
    return c


def checkin_widget(p):
    c = Card(160, 64, p)
    c.circle(10, 12, 40)
    px, py = 30, 30
    c.d.ellipse([(px - 7) * S, (py - 9) * S, (px + 7) * S, (py + 5) * S], fill="#FFFFFF")
    c.d.polygon([((px - 6) * S, (py - 1) * S), ((px + 6) * S, (py - 1) * S), (px * S, (py + 11) * S)], fill="#FFFFFF")
    c.circle(px - 2.5, py - 4.5, 5, sun=False, fill="#FF8E6B")
    c.text(60, 18, "Check-in", 15, "ink", True)
    c.text(60, 38, "Ghi nơi bạn đến", 12, "muted", maxw=92)
    return c


def bo_small(p):
    c = Card(150, 150, p)
    c.bo(27, 10, 96, "bo_wave_sunrise")
    c.text(75, 120, "Chào buổi sáng!", 14, "ink", True, "ma")
    return c


def bo_wide(p):
    # Sample = the API doc's breakfast question; chips 2 per row, full labels (BoModel.chipSlots).
    c = Card(320, 180, p)
    c.bo(14, 16, 72, "bo_curious_emerald")
    x = 96
    c.text(x, 26, "Sáng nay bạn ăn gì?", 15, "ink", True)
    c.text(x, 48, "Chạm một cái là mình ghi liền.", 13, "ink", maxw=210)
    w = (320 - 28 - 6) / 2
    labels = ["Bánh mì 20.000 ₫", "Xôi 15.000 ₫", "Không ghi bữa này"]
    for i, l in enumerate(labels):
        row, col = divmod(i, 2)
        # A lone chip on the last row takes the whole row (its neighbour slot is GONE).
        c.pill(14 + col * (w + 6), 98 + row * 38, w if i < 2 else 320 - 28, 32, l, False)
    return c


def main():
    SHEETS.mkdir(parents=True, exist_ok=True)
    widgets = {
        "next": next_widget, "today": today_widget, "habits": habits_widget, "quicklog": quicklog_widget,
        "mood": mood_widget, "checkin": checkin_widget, "bo": bo_small,
    }
    for name, f in widgets.items():
        f(LIGHT).save(name)
        f(DARK).save(name, dark=True)
    bo_wide(LIGHT).img.save(SHEETS / "preview-bo-wide.png", optimize=True)
    bo_wide(DARK).img.save(SHEETS / "preview-bo-wide-dark.png", optimize=True)
    print("previews written")


if __name__ == "__main__":
    main()
