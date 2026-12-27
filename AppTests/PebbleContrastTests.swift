import SwiftUI
import Testing
import UIKit
import WidgetKit

struct PebbleContrastTests {
  @Test(arguments: [PebbleMode.light, .dark], [UIAccessibilityContrast.normal, .high])
  func deleteAccountLabelMeetsAA(_ mode: PebbleMode, contrast: UIAccessibilityContrast) throws {
    let colors = Pebble.palette(for: mode).stopColors
    #expect(try ratio(colors.label, colors.fill, mode: mode, contrast: contrast) >= 4.5)
  }

  @Test(arguments: [PebbleMode.light, .dark], [UIAccessibilityContrast.normal, .high])
  func eraseSwitchContrast(_ mode: PebbleMode, contrast: UIAccessibilityContrast) throws {
    let palette = Pebble.palette(for: mode)
    let onTrack = mode == .light ? palette.logButtonGlyph : palette.chipGlyph
    let offKnob = mode == .light ? palette.dayLineEstimate : palette.textSecondary
    for (foreground, background) in [
      (onTrack, palette.background),
      (palette.stopLabel, onTrack),
      (palette.dayLineEstimate, palette.background),
      (offKnob, palette.surfaceRecessed),
    ] {
      #expect(try ratio(foreground, background, mode: mode, contrast: contrast) >= 3)
    }
  }

  /// Plan limits of #686. The content fill keeps a Home Screen face flat, so these pairs are what people see.
  @Test(arguments: [PebbleMode.light, .dark], [UIAccessibilityContrast.normal, .high])
  func clayWidgetContrast(_ mode: PebbleMode, contrast: UIAccessibilityContrast) throws {
    let clay: PebblePalette = mode == .light ? .clayLight : .clayDark
    let setting: ColorSchemeContrast = contrast == .high ? .increased : .standard
    let face = clay.surfaceRaised
    let key = clay.surfaceRecessed
    let edge = clay.estimateOutline(for: setting)
    let limits: [(CGFloat, [(Color, Color)])] = [
      (
        // Stop's label is a timer too. Practice sits on a chip.
        7,
        [
          (clay.textPrimary, face), (clay.logButtonLabel, key), (clay.timer, face),
          (clay.stopLabel, clay.stopFill), (clay.textPrimary, clay.chipFill),
        ]
      ),
      (4.5, [(clay.textSecondary, face), (clay.textSecondary, clay.chipFill)]),
      (
        3,
        [
          (edge, face), (edge, key), (clay.logButtonGlyph, key), (clay.stopFill, face),
          (clay.chipGlyph, clay.chipFill), (clay.separator, face), (clay.logButtonGlyph, face),
          (clay.runBar, face), (clay.estimateDash(for: setting), face),
        ]
      ),
    ]
    for (limit, pairs) in limits {
      for (index, (foreground, background)) in pairs.enumerated() {
        let measured = try ratio(foreground, background, mode: mode, contrast: contrast)
        #expect(measured >= limit, "pair \(index) of \(limit):1")
      }
    }
    #expect(setting == .standard || edge == clay.textSecondary)
  }

  @Test(arguments: [ColorScheme.light, .dark])
  func clayStaysOnTheHomeScreenInFullColor(_ scheme: ColorScheme) {
    func palette(
      _ family: WidgetFamily, _ mode: WidgetRenderingMode = .fullColor, background: Bool = true
    ) -> PebblePalette {
      .widget(scheme, family: family, mode: mode, showsBackground: background)
    }
    let app = Pebble.palette(for: scheme == .dark ? .dark : .light)
    let clay: PebblePalette = scheme == .dark ? .clayDark : .clayLight
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
      #expect(palette(family).clay && palette(family).surfaceRaised == clay.surfaceRaised)
      // Tinted and Clear, the Lock Screen's mode, StandBy.
      for other in [
        palette(family, .accented), palette(family, .vibrant), palette(family, background: false),
      ] {
        #expect(!other.clay && other.surfaceRaised == app.surfaceRaised)
      }
    }
    let lock = palette(.accessoryRectangular)
    #expect(!lock.clay && lock.surfaceRaised == app.surfaceRaised)
  }

  private func ratio(
    _ foreground: Color, _ background: Color, mode: PebbleMode,
    contrast: UIAccessibilityContrast
  ) throws -> CGFloat {
    let traits = UITraitCollection {
      $0.userInterfaceStyle = mode == .light ? .light : .dark
      $0.accessibilityContrast = contrast
    }
    func luminance(_ color: Color) throws -> CGFloat {
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      let resolved = UIColor(color).resolvedColor(with: traits)
      let isRGB = resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
      try #require(isRGB)
      #expect(alpha == 1)
      func linear(_ value: CGFloat) -> CGFloat {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    let label = try luminance(foreground)
    let fill = try luminance(background)
    return (max(label, fill) + 0.05) / (min(label, fill) + 0.05)
  }

  @Test(arguments: [PebbleMode.light, .dark])
  func estimateOutlineFollowsContrast(_ mode: PebbleMode) {
    let palette = Pebble.palette(for: mode)

    let standard = palette.estimateOutline(for: .standard)
    let increased = palette.estimateOutline(for: .increased)
    #expect(standard == palette.estimateOutline)
    #expect(increased == palette.textSecondary)
    #expect(increased != standard)
  }
}
