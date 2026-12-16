import SwiftUI
import Testing

struct PebbleContrastTests {
  @Test(arguments: [PebbleMode.light, .dark, .night])
  func estimateOutlineFollowsContrast(_ mode: PebbleMode) {
    let palette = Pebble.palette(for: mode)

    let standard = palette.estimateOutline(for: .standard)
    let increased = palette.estimateOutline(for: .increased)
    #expect(standard == palette.estimateOutline)
    #expect(increased == palette.textSecondary)
    #expect(increased != standard)
  }
}
