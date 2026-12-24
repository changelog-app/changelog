import XCTest

@MainActor
extension XCTestCase {
  func captureSavedPracticeWidget(
    in app: XCUIApplication, on springboard: XCUIApplication,
    choose: (XCUIElement, XCUIElement) -> Void, assertSaved: (String, XCUIApplication) -> Void
  ) throws -> String {
    let widgetPage = try homeWidgetPage(on: springboard)
    let realArguments = app.launchArguments
    app.terminate()
    app.launchArguments += ["-syntheticJournal", "-syntheticPracticeWidget"]
    app.launch()
    choose(app.buttons["Wet"], app.buttons["logDiaper"])
    assertSaved("Wet diaper saved", app)
    let bottle = app.buttons["logBottle"]
    XCTAssertTrue(bottle.wait(for: \.isEnabled, toEqual: true, timeout: 30))
    bottle.tap()
    let amount = app.buttons["amountChip120"]
    XCTAssertTrue(amount.waitForExistence(timeout: 10))
    amount.tap()
    app.buttons["saveBottle"].tap()
    assertSaved("Bottle saved", app)
    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(widgetPage, on: springboard)

    let feed = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label MATCHES %@", ".*Last feed, (just now|[0-9]+ minutes? ago)\\..*")
    ).firstMatch
    _ = feed.waitForExistence(timeout: 60)
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      try requireVisible(feed, "saved practice feed time", on: springboard, family: "small")
      let diaper = section("Last diaper,", on: springboard)
      try requireVisible(diaper, "practice diaper time", on: springboard, family: "small")
      XCTAssertFalse(diaper.label.contains("not logged"), diaper.label)
      // Plan #570 step 7: VoiceOver says Practice once, before the first time.
      XCTAssertTrue(section("Practice. Last feed,", on: springboard).exists)
      XCTAssertFalse(section("Practice. Last diaper,", on: springboard).exists)
      XCTAssertFalse(section("No entries yet.", on: springboard).exists)
      XCTAssertFalse(section("Unavailable", on: springboard).exists)
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "widget-home-small-practice-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    app.terminate()
    app.launchArguments = realArguments
    app.launch()
    return widgetPage
  }

  func homeWidgetPage(on springboard: XCUIApplication) throws -> String {
    let pageControl = springboard.pageIndicators["Page control"]
    XCTAssertTrue(pageControl.waitForExistence(timeout: 10))
    return try XCTUnwrap(pageControl.value as? String)
  }

  func showHomeWidgetPage(_ page: String, on springboard: XCUIApplication) throws {
    var current = try homeWidgetPage(on: springboard)
    for _ in 0..<3 where current != page {
      if current.compare(page, options: .numeric) == .orderedDescending {
        springboard.swipeRight()
      } else {
        springboard.swipeLeft()
      }
      settle()
      current = try homeWidgetPage(on: springboard)
    }
    XCTAssertEqual(current, page)
  }
}
