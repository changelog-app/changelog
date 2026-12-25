import SwiftUI
import Testing
import UIKit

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
