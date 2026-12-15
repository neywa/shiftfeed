#!/usr/bin/env python3
"""Generate app/web/icons/og-image.png, the 1200x630 link-preview image.

Run from anywhere: python3 tool/make_og_image.py

Uses ImageMagick 7 (`magick`), called with an argument list (no shell). Pillow
was not available on the machine that made the committed image; this script is
stdlib-only, so it adds no dependency to the app or the scraper.

Layout: #0D0D0D background, the app icon on the left, "ShiftFeed" in IBM Plex
Sans Bold (white) and the tagline in IBM Plex Sans Regular (light grey) on the
right.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICON = ROOT / "app/web/icons/Icon-512.png"
FONT_BOLD = ROOT / "app/assets/fonts/IBMPlexSans-Bold.ttf"
FONT_REGULAR = ROOT / "app/assets/fonts/IBMPlexSans-Regular.ttf"
OUT = ROOT / "app/web/icons/og-image.png"

WIDTH, HEIGHT = 1200, 630
BACKGROUND = "#0D0D0D"
TITLE_COLOR = "#FFFFFF"
TAGLINE_COLOR = "#BDBDBD"
TAGLINE = "OpenShift news, CVE alerts and release tracking"

ICON_SIZE = 340
ICON_CORNER_RADIUS = 104  # on the 512px source
ICON_X = 90
TEXT_X = ICON_X + ICON_SIZE + 70  # 500
TEXT_WIDTH = WIDTH - TEXT_X - 80  # 620
TITLE_POINTSIZE = 110
TAGLINE_POINTSIZE = 44

MAX_BYTES = 300 * 1024


def main() -> int:
    magick = shutil.which("magick")
    if magick is None:
        print("ImageMagick 7 (`magick`) is required", file=sys.stderr)
        return 1
    for path in (ICON, FONT_BOLD, FONT_REGULAR):
        if not path.is_file():
            print(f"missing input: {path}", file=sys.stderr)
            return 1

    icon_y = (HEIGHT - ICON_SIZE) // 2
    title_y = 175
    tagline_y = title_y + 150

    cmd = [
        magick,
        "-size", f"{WIDTH}x{HEIGHT}", f"xc:{BACKGROUND}",
        # Icon, resized and placed on the left, vertically centred.
        # Icon-512.png is opaque with white corners outside its rounded tile,
        # so mask them off (the tile's own corner radius is ~100px; 104 keeps
        # every white pixel out).
        "(", str(ICON),
        "(", "+clone", "-alpha", "transparent", "-fill", "white",
        "-draw", f"roundrectangle 0,0 511,511 {ICON_CORNER_RADIUS},{ICON_CORNER_RADIUS}",
        ")",
        "-alpha", "set", "-compose", "DstIn", "-composite", "-compose", "Over",
        "-resize", f"{ICON_SIZE}x{ICON_SIZE}", ")",
        "-geometry", f"+{ICON_X}+{icon_y}", "-composite",
        # Title.
        "(", "-background", "none", "-fill", TITLE_COLOR,
        "-font", str(FONT_BOLD), "-pointsize", str(TITLE_POINTSIZE),
        "label:ShiftFeed", ")",
        "-geometry", f"+{TEXT_X}+{title_y}", "-composite",
        # Tagline, word-wrapped to the text column.
        "(", "-background", "none", "-fill", TAGLINE_COLOR,
        "-font", str(FONT_REGULAR), "-pointsize", str(TAGLINE_POINTSIZE),
        "-size", f"{TEXT_WIDTH}x", f"caption:{TAGLINE}", ")",
        "-geometry", f"+{TEXT_X}+{tagline_y}", "-composite",
        "-strip",
        "-define", "png:compression-level=9",
        f"PNG24:{OUT}",
    ]
    subprocess.run(cmd, check=True)

    size = subprocess.run(
        [magick, "identify", "-format", "%wx%h", str(OUT)],
        check=True, capture_output=True, text=True,
    ).stdout.strip()
    nbytes = OUT.stat().st_size
    print(f"{OUT.relative_to(ROOT)}: {size}, {nbytes} bytes")
    if size != f"{WIDTH}x{HEIGHT}":
        print(f"expected {WIDTH}x{HEIGHT}, got {size}", file=sys.stderr)
        return 1
    if nbytes >= MAX_BYTES:
        print(f"over {MAX_BYTES} bytes", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
