#!/usr/bin/env python3
"""Render HTML mockups to PNG with headless Chrome (owner 2026-12-21, ADR 0020). Linux or macOS, no Xcode.

python3 scripts/design/render.py docs/design/mockups/<topic>/r1/*.html
Each page renders to the PNG beside it: 402x874 pt at 3x = 1206x2622 px (iPhone 17 Pro). `--size 402x874` overrides.
Without SF Pro Rounded (Linux: scripts/design/fonts.sh) every PNG gets a red "fallback font" bar. Pages must load
nothing from the network: synthetic, self-contained HTML only.
"""

import argparse
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys

BROWSERS = ("google-chrome", "google-chrome-stable", "chromium", "chromium-browser")
MAC_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
MAC_ROUNDED = "/System/Library/Fonts/SFNSRounded.ttf"
SCALE = 3
REMOTE = re.compile(r"""(?:src|href|action)\s*=\s*["']?\s*(?:https?:)?//|url\(\s*["']?\s*(?:https?:)?//|@import""", re.I)
BASELINE = Path(__file__).resolve().parents[2] / "docs/design/mockups/baseline"
STAMP = ('<div style="position:fixed;left:0;right:0;bottom:0;z-index:2147483647;background:#B00020;color:#FFFFFF;'
         'font:600 13px/26px sans-serif;text-align:center;letter-spacing:0.04em">fallback font</div>')


def browser():
    if os.environ.get("CHROME"):
        return os.environ["CHROME"]
    for name in BROWSERS:
        if found := shutil.which(name):
            return found
    if Path(MAC_CHROME).exists():
        return MAC_CHROME
    raise SystemExit("No Chrome or Chromium found. Set CHROME=/path/to/chrome.")


def sf_fonts():
    """True when SF Pro Rounded renders: installed for fontconfig (Linux) or the macOS system copy."""
    if sys.platform == "darwin":
        return Path(MAC_ROUNDED).exists()
    try:
        families = subprocess.run(["fc-list", ":", "family"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return "SF Pro Rounded" in families


def page(html, real):
    """HTML to render: macOS maps the system SF Pro Rounded; without SF fonts, stamp the fallback bar."""
    extra = ""
    if real and sys.platform == "darwin":
        extra += f'<style>@font-face{{font-family:"SF Pro Rounded";src:url("file://{MAC_ROUNDED}")}}</style>'
    if not real:
        extra += STAMP
    if not extra:
        return html
    return re.sub(r"(?i)</body>", lambda _: extra + "</body>", html, count=1) if re.search(r"(?i)</body>", html) \
        else html + extra


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        raise SystemExit(f"{path}: not a PNG")
    return struct.unpack(">II", head[16:24])


def render(source, size, chrome, real, scale=SCALE):
    source = Path(source).resolve()
    html = source.read_text(encoding="utf-8")
    if REMOTE.search(html):
        raise SystemExit(f"{source}: loads something from the network. Keep mockups self-contained.")
    missing = sorted({n for n in re.findall(r"baseline/([a-z0-9][a-z0-9-]*\.png)", html) if not (BASELINE / n).exists()})
    if missing:
        raise SystemExit(f"{source}: real-app screenshot missing: {', '.join(missing)}. Run scripts/design/baseline.py "
                         "and pick names from docs/design/mockups/baseline/.")
    target = source.with_suffix(".png")
    temp = source.with_name(f".render-{source.name}")
    temp.write_text(page(html, real), encoding="utf-8")
    try:
        width, height = size
        subprocess.run([chrome, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
                        "--no-default-browser-check", "--disable-extensions", "--disable-background-networking",
                        *(["--no-sandbox"] if sys.platform.startswith("linux") else []),
                        f"--force-device-scale-factor={scale}", f"--window-size={width},{height}",
                        "--virtual-time-budget=3000", f"--screenshot={target}", temp.as_uri()],
                       check=True, capture_output=True, timeout=120)
    finally:
        temp.unlink(missing_ok=True)
    if png_size(target) != (width * scale, height * scale):
        raise SystemExit(f"{target}: rendered {png_size(target)}, expected {(width * scale, height * scale)}")
    return target


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("pages", nargs="+", help="HTML files; each renders to the .png beside it")
    parser.add_argument("--size", default="402x874", help="CSS viewport in points, WIDTHxHEIGHT (default 402x874)")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"[1-9]\d{1,3}x[1-9]\d{1,3}", args.size):
        raise SystemExit("--size must look like 402x874")
    size = tuple(int(v) for v in args.size.split("x"))
    chrome, real = browser(), sf_fonts()
    if not real:
        print("SF Pro Rounded not installed: stamping each PNG \"fallback font\". Run scripts/design/fonts.sh.",
              file=sys.stderr)
    for name in args.pages:
        print(render(name, size, chrome, real))


if __name__ == "__main__":
    main()
