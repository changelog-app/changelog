import json
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOKENS = json.loads((ROOT / "docs/design/pebble-tokens.json").read_text())


def swift_palettes():
    source = (ROOT / "App/Pebble/PebbleTokens.swift").read_text()
    palettes = {}
    for mode, fields in re.findall(
        r"static let (\w+) = Self\((.*?)\)\s*(?=static let|\})", source, re.S
    ):
        palette = {}
        for key, hex_value, opacity in re.findall(
            r"(\w+):\s*(?:Color\(rgb:\s*0x([0-9A-Fa-f]{6})"
            r"(?:,\s*opacity:\s*([\d.]+))?\)|nil)",
            fields,
        ):
            color = "#" + hex_value.upper() if hex_value else None
            palette[key] = {"hex": color, "opacity": float(opacity)} if opacity else color
        palettes[mode] = palette
    return palettes


def channels(hex_color):
    return tuple(int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5))


def over(foreground, background):
    alpha = foreground["opacity"]
    return tuple(
        front * alpha + back * (1 - alpha)
        for front, back in zip(channels(foreground["hex"]), channels(background))
    )


def luminance(rgb):
    linear = [
        value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4
        for value in rgb
    ]
    return sum(channel * weight for channel, weight in zip(linear, (0.2126, 0.7152, 0.0722)))


class PebbleTokenTests(unittest.TestCase):
    def test_swift_palettes_match_design_tokens(self):
        self.assertEqual(swift_palettes(), TOKENS["color"])

    def test_radial_palette_matches_quick_log_addendum(self):
        expected = {
            "light": ("#F6EBD9", 230, "#8A7457"),
            "dark": ("#1A150F", 230, "#857560"),
            "night": ("#000000", 240, "#7F5227"),
        }
        for mode, (scrim, alpha, outline) in expected.items():
            with self.subTest(mode=mode):
                colors = TOKENS["color"][mode]
                self.assertEqual(colors["radialScrim"], {"hex": scrim, "opacity": alpha / 255})
                self.assertEqual(colors["radialChipOutline"], outline)

    def test_wcag_pairs_from_section_15(self):
        pairs = (
            ("textPrimary", "background", 7),
            ("textPrimary", "surfaceRecessed", 7),
            ("textSecondary", "background", 4.5),
            ("textSecondary", "surfaceRecessed", 4.5),
            ("timer", "surfaceRecessed", 7),
            ("chipGlyph", "chipFill", 3),
            ("runBar", "surfaceRecessed", 3),
            ("dayLineEstimate", "surfaceRecessed", 3),
            ("logButtonLabel", "logButtonFill", 4.5),
            ("logButtonGlyph", "logButtonFill", 3),
            ("stopLabel", "stopFill", 4.5),
            ("destructiveText", "surfaceRaised", 4.5),
            ("destructiveText", "sheetBackground", 4.5),
            ("estimateOutline", "background", 3),
            ("tabInactive", "mockGlassBar", 4.5),
        )
        for mode, colors in TOKENS["color"].items():
            night_pair = (
                ("controlOutline", "background", 3),
                ("nightStopOutline", "background", 3),
            ) if mode == "night" else ()
            for foreground, background, target in pairs + night_pair:
                with self.subTest(mode=mode, foreground=foreground, background=background):
                    surface = colors[background]
                    rgb = over(surface, colors["background"]) if isinstance(surface, dict) else channels(surface)
                    dim, bright = sorted((luminance(channels(colors[foreground])), luminance(rgb)))
                    self.assertGreaterEqual((bright + 0.05) / (dim + 0.05), target)
