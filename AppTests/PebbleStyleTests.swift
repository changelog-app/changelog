import SwiftUI
import Testing

struct PebbleStyleTests {
  @Test func stillMotionPolicy() {
    #expect(PebbleMode.night.isStill(reduceMotion: false))
    #expect(PebbleMode.light.isStill(reduceMotion: true))
    #expect(!PebbleMode.light.isStill(reduceMotion: false))
    #expect(!PebbleMode.dark.isStill(reduceMotion: false))
  }

  @MainActor @Test func dayRestoresDefaultTabTintFromAnotherTab() throws {
    let tabs = UITabBarController()
    let appearance = NightTabStyle.Appearance()
    let today = NightTabStyle.Controller(appearance: appearance)
    let timeline = NightTabStyle.Controller(appearance: appearance)
    today.tabBarItem.image = UIImage(systemName: "clock")
    today.tabBarItem.selectedImage = UIImage(systemName: "clock.fill")
    timeline.tabBarItem.image = UIImage(systemName: "list.bullet")
    tabs.setViewControllers([today, timeline], animated: false)
    let standard = UITabBarAppearance()
    standard.stackedLayoutAppearance.normal.iconColor = .brown
    standard.stackedLayoutAppearance.selected.iconColor = .systemOrange
    tabs.tabBar.standardAppearance = standard
    tabs.tabBar.scrollEdgeAppearance = nil

    today.update(mode: .night)
    tabs.selectedIndex = 1
    timeline.update(mode: .night)
    let inactive = UIColor(Pebble.palette(for: .night).tabInactive)
    let scrollEdge = try #require(tabs.tabBar.scrollEdgeAppearance)
    for style in [tabs.tabBar.standardAppearance, scrollEdge] {
      #expect(style.stackedLayoutAppearance.selected.iconColor == .systemOrange)
      for layout in [
        style.stackedLayoutAppearance, style.inlineLayoutAppearance,
        style.compactInlineLayoutAppearance,
      ] {
        #expect(layout.normal.iconColor == inactive)
        #expect(layout.normal.titleTextAttributes[.foregroundColor] as? UIColor == inactive)
      }
    }

    timeline.update(mode: .light)
    #expect(tabs.tabBar.standardAppearance.stackedLayoutAppearance.normal.iconColor == .brown)
    #expect(tabs.tabBar.scrollEdgeAppearance == nil)
    #expect(today.tabBarItem.image?.isSymbolImage == true)
    #expect(today.tabBarItem.selectedImage?.isSymbolImage == true)
  }

  @MainActor @Test func todayGlyphGrowsAtAX5WithinCap() {
    let proposal = CGSize(width: 200, height: 200)
    let glyph = TodayGlyph(image: Image(systemName: "circle"))
    let standard = UIHostingController(rootView: glyph.environment(\.dynamicTypeSize, .large))
    let ax5 = UIHostingController(rootView: glyph.environment(\.dynamicTypeSize, .accessibility5))
    let standardSize = standard.sizeThatFits(in: proposal)
    let axSize = ax5.sizeThatFits(in: proposal)

    #expect(standardSize.width == Pebble.Size.chipGlyphToday)
    #expect(axSize.width > standardSize.width)
    #expect(axSize.width <= Pebble.Size.chipGlyphTodayMax)
    #expect(axSize.width == axSize.height)
  }
}
