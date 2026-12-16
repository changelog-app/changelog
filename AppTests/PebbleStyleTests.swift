import SwiftUI
import Testing

struct PebbleStyleTests {
  @Test func stillMotionPolicy() {
    #expect(PebbleMode.night.isStill(reduceMotion: false))
    #expect(PebbleMode.light.isStill(reduceMotion: true))
    #expect(!PebbleMode.light.isStill(reduceMotion: false))
    #expect(!PebbleMode.dark.isStill(reduceMotion: false))
  }

  @MainActor @Test func dayRestoresDefaultTabTintFromAnotherTab() {
    let tabs = UITabBarController()
    let today = NightTabStyle.Controller()
    let timeline = NightTabStyle.Controller()
    tabs.setViewControllers([today, timeline], animated: false)

    today.update(mode: .night)
    #expect(tabs.tabBar.unselectedItemTintColor == UIColor(Pebble.palette(for: .night).tabInactive))

    tabs.selectedIndex = 1
    timeline.update(mode: .night)
    #expect(tabs.tabBar.unselectedItemTintColor == UIColor(Pebble.palette(for: .night).tabInactive))
    timeline.update(mode: .light)
    #expect(tabs.tabBar.unselectedItemTintColor == nil)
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
