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
    let images = NightTabStyle.Images()
    let today = NightTabStyle.Controller(images: images)
    let timeline = NightTabStyle.Controller(images: images)
    today.tabBarItem.image = UIImage(systemName: "clock")
    timeline.tabBarItem.image = UIImage(systemName: "list.bullet")
    tabs.setViewControllers([today, timeline], animated: false)
    let original = today.tabBarItem.image

    today.update(mode: .night)
    #expect(tabs.tabBar.unselectedItemTintColor == UIColor(Pebble.palette(for: .night).tabInactive))
    for item in tabs.tabBar.items ?? [] {
      #expect(item.image?.renderingMode == .alwaysOriginal)
      #expect(item.selectedImage?.renderingMode == .alwaysOriginal)
      #expect(item.image?.isSymbolImage == false)
      #expect(item.selectedImage?.isSymbolImage == false)
    }

    tabs.selectedIndex = 1
    timeline.update(mode: .night)
    #expect(tabs.tabBar.unselectedItemTintColor == UIColor(Pebble.palette(for: .night).tabInactive))
    timeline.update(mode: .light)
    #expect(tabs.tabBar.unselectedItemTintColor == nil)
    #expect(today.tabBarItem.image === original)
    #expect(today.tabBarItem.selectedImage == nil)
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
