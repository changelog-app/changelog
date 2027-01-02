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
    def test_flat_surfaces(self):
        self.assertNotIn("shadow", TOKENS)
        self.assertNotIn("grain", TOKENS)
        self.assertNotIn("nightBand", TOKENS["dayLine"])
        self.assertNotIn("largeTray", TOKENS["widget"])
        self.assertNotIn("trayGap", TOKENS["widget"]["gap"])
        self.assertNotIn("nightRadius", TOKENS["widget"]["lockLine"])
        self.assertNotIn("nightOpacity", TOKENS["widget"]["lockLine"])
        self.assertNotIn("warmShadow", (ROOT / "App/Pebble/PebbleTokens.swift").read_text())
        for folder in ("App", "Shared", "Widgets"):
            for path in (ROOT / folder).rglob("*.swift"):
                with self.subTest(path=path):
                    self.assertNotRegex(path.read_text(), r'\.shadow\s*\(|"PebbleGrain"')

    def test_swift_palettes_match_design_tokens(self):
        self.assertEqual(swift_palettes(), TOKENS["color"])

    def test_swift_undo_window_matches_design_token(self):
        source = (ROOT / "App/Pebble/PebbleTokens.swift").read_text()
        seconds = re.search(r"undoAutoDismiss: Duration = \.seconds\((\d+)\)", source)[1]
        self.assertEqual(int(seconds), TOKENS["motion"]["banner"]["undoAutoDismissSeconds"])

    def test_swift_clay_matches_design_tokens(self):
        source = (ROOT / "App/Pebble/PebbleWidgetPalette.swift").read_text()
        clay = {mode.lower(): {key: f"#{value}" for key, value in re.findall(r"(\w+): Color\(rgb: 0x(\w{6})\)", body)}
                for mode, body in re.findall(r"static let clay(\w+) = Self\((.*?)\)\n\n", source, re.S)}
        self.assertEqual(clay, {mode: TOKENS["widget"]["clay"][mode] for mode in ("light", "dark")})

    def test_swift_lock_line_matches_design_tokens(self):
        source = (ROOT / "App/Pebble/PebbleWidgetTokens.swift").read_text()
        body = re.search(r"struct LockLine \{(.*?)\n  \}", source, re.S)[1]
        fields = re.findall(r"let (\w+): (?:CGFloat|Double|\[CGFloat\]) = ([^\n]+)", body)
        self.assertEqual({key: json.loads(value) for key, value in fields}, TOKENS["widget"]["lockLine"])

    def test_swift_next_feed_comparison_matches_design_tokens(self):
        source = (ROOT / "App/Pebble/PebbleWidgetTokens.swift").read_text()
        body = re.search(r"struct NextFeedComparison \{(.*?)\n  \}", source, re.S)[1]
        fields = dict(re.findall(r"let (\w+): CGFloat = (\d+)", body))
        self.assertEqual({key: int(value) for key, value in fields.items()},
                         {key: value for key, value in TOKENS["widget"]["sizes"]["nextFeedComparison"].items()
                          if key != "source"})

    def test_qa_widgets_match_the_measured_reference_phone(self):
        source = (ROOT / "App/QAWidgetReference.swift").read_text()
        fields = dict(re.findall(r"let (\w+): \[CGFloat\] = (\[[^\n]+\])", source))
        phone = next(phone for phone in TOKENS["widget"]["sizes"]["phones"] if phone["screen"] == "402x874")
        for family in ("small", "medium", "large"):
            for kind in ("frame", "content"):
                self.assertEqual(json.loads(fields[family + kind.capitalize()]), phone[family][kind])
        self.assertEqual(json.loads(fields["rectangularContent"]), phone["rectangular"]["content"])

    def test_swift_settings_sizes_match_design_tokens(self):
        source = "\n".join((ROOT / "App/Pebble" / path).read_text()
                           for path in ("PebbleTokens.swift", "PebbleSettingsTokens.swift", "PebbleTrendsTokens.swift",
                                        "PebbleBottomBarTokens.swift"))
        for name in ("settingsGroup", "pebbleSwitch", "unitToggle", "logButtonPreview", "trends", "bottomBar"):
            with self.subTest(token=name):
                enum = name[0].upper() + name[1:]
                body = re.search(rf"enum {enum} \{{(.*?)\n  \}}", source, re.S)[1]
                for key, value in TOKENS["size"][name].items():
                    if key == "rowPadding":
                        insets = dict(re.findall(r"(top|leading|bottom|trailing): (\d+)", body))
                        self.assertEqual([int(insets[edge]) for edge in
                                          ("top", "trailing", "bottom", "leading")], value)
                    else:
                        self.assertEqual(float(re.search(rf"\blet {key}: CGFloat = ([\d.]+)", body)[1]),
                                         value)

    def test_radial_palette_matches_quick_log_addendum(self):
        expected = {
            "light": ("#F6EBD9", 230, "#8A7457"),
            "dark": ("#1A150F", 230, "#857560"),
        }
        self.assertEqual(TOKENS["color"].keys(), expected.keys())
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
            ("dayLineEstimate", "background", 3),
            ("dayLineEstimate", "surfaceRaised", 3),
            ("logButtonLabel", "surfaceRecessed", 4.5),
            ("logButtonGlyph", "surfaceRecessed", 3),
            ("logButtonGlyph", "background", 3),
            ("logButtonLabel", "logButtonFill", 4.5),
            ("logButtonGlyph", "logButtonFill", 3),
            ("stopLabel", "stopFill", 4.5),
            ("destructiveText", "surfaceRaised", 4.5),
            ("destructiveText", "sheetBackground", 4.5),
            ("estimateOutline", "background", 3),
            ("tabInactive", "mockGlassBar", 4.5),
        )
        for mode, colors in TOKENS["color"].items():
            switch_track = {"light": "logButtonGlyph", "dark": "chipGlyph"}[mode]
            settings_pairs = (
                ("textPrimary", "surfaceRaised", 4.5),
                ("textSecondary", "surfaceRaised", 4.5),
                (switch_track, "surfaceRaised", 3),
                ("stopLabel", switch_track, 3),
                ("dayLineEstimate", "surfaceRaised", 3),
                ("chipGlyph", "surfaceRecessed", 3),
            )
            for foreground, background, target in pairs + settings_pairs:
                with self.subTest(mode=mode, foreground=foreground, background=background):
                    surface = colors[background]
                    rgb = over(surface, colors["background"]) if isinstance(surface, dict) else channels(surface)
                    dim, bright = sorted((luminance(channels(colors[foreground])), luminance(rgb)))
                    self.assertGreaterEqual((bright + 0.05) / (dim + 0.05), target)

    def test_widget_face_and_key_contrast(self):
        pairs = (
            ("surfaceRaised", "surfaceRecessed", 1.1),
            ("dayLineEstimate", "surfaceRaised", 3),
            ("textSecondary", "surfaceRaised", 4.5),
            ("logButtonLabel", "surfaceRecessed", 4.5),
            ("logButtonGlyph", "surfaceRecessed", 3),
            ("stopFill", "surfaceRaised", 3),
            ("stopLabel", "stopFill", 4.5),
            # Increased outlines and future axis use textSecondary.
            ("textSecondary", "surfaceRecessed", 3),
        )
        for mode, colors in TOKENS["color"].items():
            for foreground, background, target in pairs:
                with self.subTest(mode=mode, foreground=foreground, background=background):
                    dim, bright = sorted(luminance(channels(colors[key])) for key in (foreground, background))
                    self.assertGreaterEqual((bright + 0.05) / (dim + 0.05), target)
