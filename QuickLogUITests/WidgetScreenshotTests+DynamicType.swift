import XCTest

@MainActor
extension WidgetScreenshotTests {
  func assertLargeTotalsAtCap(in app: XCUIApplication) {
    for state in ["idle", "running"] {
      launchCareFace(app, state: state, mode: "light", sizeCategory: "AccessibilityXXXL")
      let large = element("widget-large", in: app)
      XCTAssertTrue(large.waitForExistence(timeout: Self.busyTimeout))
      let totals = large.descendants(matching: .any)
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Today:")).firstMatch
      XCTAssertTrue(totals.exists, "Large totals dropped at xxLarge (\(state))")
      XCTAssertTrue(large.frame.contains(totals.frame), "Large totals overflow (\(state))")
    }
  }

  func captureSmallHeroesAtCap(in app: XCUIApplication) {
    for (state, length, speech) in [
      ("running", "short", "12 minutes elapsed"), ("heroLong", "long", "2 hours 21 minutes ago"),
    ] {
      launchCareFace(app, state: state, mode: "light", sizeCategory: "L")
      let small = element("widget-small", in: app)
      let hero = small.descendants(matching: .any)
        .matching(NSPredicate(format: "label CONTAINS %@", speech)).firstMatch
      XCTAssertTrue(hero.waitForExistence(timeout: Self.busyTimeout))
      let baseline = hero.frame.height
      for mode in ["light", "dark"] {
        launchCareFace(app, state: state, mode: mode, sizeCategory: "XXL")
        XCTAssertTrue(hero.waitForExistence(timeout: Self.busyTimeout))
        XCTAssertTrue(small.frame.contains(hero.frame))
        if length == "short" {
          XCTAssertGreaterThan(hero.frame.height, baseline, "Short hero must grow")
        } else {
          XCTAssertEqual(hero.frame.height, baseline, accuracy: 1, "Long hero must keep its size")
        }
        let attachment = XCTAttachment(screenshot: small.screenshot())
        attachment.name = "widget-face-small-xxl-\(length)-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
  }

  private func launchCareFace(
    _ app: XCUIApplication, state: String, mode: String, sizeCategory: String
  ) {
    app.terminate()
    app.launchArguments =
      ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
      + widgetFaceArguments(state, mode: mode)
      + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(sizeCategory)"]
    app.launch()
  }
}
