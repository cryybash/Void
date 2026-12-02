"""Draw capture.nim's JSON frames as full-screen PNGs (CPU only, Pillow).

    uv run --no-project --with pillow python tools/screenshots/render.py JSON_DIR OUT_DIR

Each frame is 160 x 40 cells at 16 x 36 px: 2560 x 1440. The font is
JetBrains Mono (Nerd Font Mono), from ~/.local/share/fonts or the system.
Cells in the terminal's own colours (the "void" theme) get DEFAULT_FG/BG.
"""

import json
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

CELL_W, CELL_H = 16, 36
FONT_SIZE = 26.67           # JetBrains Mono: advance 0.6 em = 16 px, ascent+descent 36 px
DEFAULT_FG, DEFAULT_BG = "#d7dae0", "#16181d"
FONT_DIRS = [Path.home() / ".local/share/fonts", Path("/usr/share/fonts/TTF")]
FONT_NAMES = {
    (False, False): ["JetBrainsMonoNerdFontMono-Regular.ttf", "JetBrainsMono-Regular.ttf"],
    (True, False): ["JetBrainsMonoNerdFontMono-Bold.ttf", "JetBrainsMono-Bold.ttf"],
    (False, True): ["JetBrainsMonoNerdFontMono-Italic.ttf", "JetBrainsMono-Italic.ttf"],
    (True, True): ["JetBrainsMonoNerdFontMono-BoldItalic.ttf", "JetBrainsMono-BoldItalic.ttf"],
}


def _font(bold, italic):
    for name in FONT_NAMES[(bold, italic)]:
        for d in FONT_DIRS:
            if (d / name).exists():
                return ImageFont.truetype(str(d / name), FONT_SIZE)
    raise SystemExit(f"font not found: {FONT_NAMES[(bold, italic)]}")


FONTS = {k: _font(*k) for k in FONT_NAMES}


def _rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))


def _mix(a, b, t):
    a, b = _rgb(a), _rgb(b)
    return "#%02x%02x%02x" % tuple(round(x * t + y * (1 - t)) for x, y in zip(a, b))


def render(frame):
    w, h = frame["w"], frame["h"]
    img = Image.new("RGB", (w * CELL_W, h * CELL_H), DEFAULT_BG)
    d = ImageDraw.Draw(img)
    cx, cy = frame["cursor"]
    rows = frame["rows"]
    for y, row in enumerate(rows):
        top = y * CELL_H
        # backgrounds of the row first, then its text (glyphs may overhang a little)
        cells = []
        for x, (text, fg, bg, attrs) in enumerate(row):
            fg, bg = fg or DEFAULT_FG, bg or DEFAULT_BG
            if "aReverse" in attrs:
                fg, bg = bg, fg
            if (x, y) == (cx, cy) and frame["shape"] != "" :
                if "bar" in frame["shape"].lower() or frame["shape"].endswith("5 q") \
                        or frame["shape"].endswith("6 q"):
                    pass                                  # drawn after the text
                else:
                    fg, bg = bg, fg                       # block cursor
            if "aDim" in attrs:
                fg = _mix(fg, bg, 0.55)
            cells.append((x, text, fg, bg, attrs))
            d.rectangle([x * CELL_W, top, (x + 1) * CELL_W - 1, top + CELL_H - 1], fill=bg)
        for x, text, fg, bg, attrs in cells:
            left = x * CELL_W
            if text == "█":                               # solid, no seams between rows
                d.rectangle([left, top, left + CELL_W - 1, top + CELL_H - 1], fill=fg)
            elif text.strip():
                font = FONTS[("aBold" in attrs, "aItalic" in attrs)]
                d.text((left, top), text, font=font, fill=fg)
            if "aUnderline" in attrs or "aUndercurl" in attrs:
                d.line([left, top + CELL_H - 5, left + CELL_W - 1, top + CELL_H - 5], fill=fg, width=2)
            if "aStrike" in attrs:
                d.line([left, top + CELL_H // 2, left + CELL_W - 1, top + CELL_H // 2], fill=fg, width=2)
    if 0 <= cx < w and 0 <= cy < h and frame["shape"] and \
            (frame["shape"].endswith("5 q") or frame["shape"].endswith("6 q")):
        fg = rows[cy][cx][1] or DEFAULT_FG
        d.rectangle([cx * CELL_W, cy * CELL_H, cx * CELL_W + 2, (cy + 1) * CELL_H - 1], fill=fg)
    return img


def main():
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    themes = []
    for p in sorted(src.glob("*.json")):
        frame = json.loads(p.read_text())
        img = render(frame)
        if frame["name"].startswith("theme-"):
            themes.append((frame["theme"], img))
            continue
        img.save(out / f"{frame['name']}.png", optimize=True)
        print("wrote", out / f"{frame['name']}.png")
    if themes:
        # 2 x 2 gallery, the size of one frame; each tile half a frame
        tw, th = themes[0][1].width // 2, themes[0][1].height // 2
        gap = 8
        sheet = Image.new("RGB", (2 * tw + 3 * gap, 2 * th + 3 * gap), "#0b0b0f")
        order = ["void", "graphite", "phosphor", "spiderman"]
        themes.sort(key=lambda t: order.index(t[0]) if t[0] in order else 99)
        for i, (_, img) in enumerate(themes[:4]):
            x, y = gap + (i % 2) * (tw + gap), gap + (i // 2) * (th + gap)
            sheet.paste(img.resize((tw, th), Image.LANCZOS), (x, y))
        sheet.save(out / "07-themes.png", optimize=True)
        print("wrote", out / "07-themes.png")


if __name__ == "__main__":
    main()
