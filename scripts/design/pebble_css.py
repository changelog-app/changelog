"""Pebble tokens as CSS custom properties for HTML mockups (ADR 0020).

python3 scripts/design/pebble_css.py > docs/design/mockups/pebble.css
tests/test_design.py keeps the committed file equal to this output. Mockups set `class="light|dark"` on <html>.
"""

import json
from pathlib import Path

TOKENS = Path(__file__).resolve().parents[2] / "docs/design/pebble-tokens.json"
KEYWORDS = {"capsule": "999px", "circle": "50%"}
FONTS = {
    "font-rounded": '"SF Pro Rounded", ui-rounded, "Inter", system-ui, sans-serif',
    "font-text": '"SF Pro Text", "SF Pro", -apple-system, "Inter", system-ui, sans-serif',
    "font-display": '"SF Pro Display", "SF Pro", -apple-system, "Inter", system-ui, sans-serif',
    "font-mono": '"SF Mono", ui-monospace, "DejaVu Sans Mono", monospace',
}


def kebab(name):
    return "".join(f"-{c.lower()}" if c.isupper() else c for c in name)


def color(value):
    if isinstance(value, str):
        return value
    hex_ = value["hex"].lstrip("#")
    r, g, b = (int(hex_[i:i + 2], 16) for i in (0, 2, 4))
    return f"rgba({r}, {g}, {b}, {round(value['opacity'], 3)})"


def css(tokens):
    lines = ["/* Generated from pebble-tokens.json by scripts/design/pebble_css.py. Do not edit. */", "", ":root {"]
    lines += [f"  --{name}: {value};" for name, value in FONTS.items()]
    for group in ("radius", "spacing"):
        for name, value in tokens[group].items():
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                lines.append(f"  --{group}-{kebab(name)}: {value:g}px;")
            elif value in KEYWORDS:
                lines.append(f"  --{group}-{kebab(name)}: {KEYWORDS[value]};")
    sizes = tokens["widget"]["sizes"]
    phone = next(p for p in sizes["phones"] if p["screen"] == "402x874")  # Mockups draw whole points.
    for family in ("small", "medium", "large"):
        for side, value in zip(("width", "height"), phone[family]["frame"]):
            lines.append(f"  --widget-{family}-{side}: {round(value)}px;")
    comparison = sizes["nextFeedComparison"]
    for name in ("narrow", "reference", "wide", "height"):
        lines.append(f"  --next-feed-{name}: {comparison[name]:g}px;")
    lines.append("}")
    for mode, palette in tokens["color"].items():
        selector = ":root, .light" if mode == "light" else f".{mode}"
        lines += ["", f"{selector} {{"]
        lines += [f"  --{kebab(name)}: {color(value)};" for name, value in palette.items() if value is not None]
        lines.append("}")
    lines += ["", "html, body { margin: 0; background: var(--background); color: var(--text-primary); "
              "font-family: var(--font-rounded); -webkit-font-smoothing: antialiased; }"]
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    print(css(json.loads(TOKENS.read_text())), end="")
