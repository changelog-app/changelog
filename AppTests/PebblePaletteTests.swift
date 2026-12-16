import SwiftUI
import Testing

struct PebblePaletteTests {
  @Test(arguments: [PebbleMode.light, .dark, .night])
  func estimateOutlineFollowsContrast(_ mode: PebbleMode) {
    let palette = Pebble.palette(for: mode)

    #expect(palette.estimateOutline(for: .standard) == palette.estimateOutline)
    #expect(palette.estimateOutline(for: .increased) == palette.textSecondary)
  }
}
