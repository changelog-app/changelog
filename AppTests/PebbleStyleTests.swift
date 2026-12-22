import SwiftUI
import Testing

struct PebbleStyleTests {
  @Test(arguments: [22, 23, 0, 3, 5])
  func overridesLightWithDarkOvernight(hour: Int) {
    #expect(PebbleMode.preferredScheme(hour: hour) == .dark)
  }

  @Test(arguments: [6, 12, 21])
  func clearsOverrideToFollowSystemDuringDay(hour: Int) {
    #expect(PebbleMode.preferredScheme(hour: hour) == nil)
  }

  @MainActor @Test func todayChipGrowsAtAX5WithinCap() {
    let proposal = CGSize(width: 200, height: 200)
    let chip = GlyphChip(image: Image(systemName: "circle"))
    let standard = UIHostingController(rootView: chip.environment(\.dynamicTypeSize, .large))
    let ax5 = UIHostingController(rootView: chip.environment(\.dynamicTypeSize, .accessibility5))
    let standardSize = standard.sizeThatFits(in: proposal)
    let axSize = ax5.sizeThatFits(in: proposal)

    #expect(standardSize.width == Pebble.Size.chipToday)
    #expect(axSize.width > standardSize.width)
    #expect(axSize.width <= Pebble.Size.chipTodayMax)
    #expect(axSize.width == axSize.height)
  }
}
