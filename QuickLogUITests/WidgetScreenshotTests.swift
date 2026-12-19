import XCTest

final class WidgetScreenshotTests: XCTestCase {
  private enum HomeSize: String, CaseIterable {
    case small, medium, large

    var galleryPage: Int {
      switch self {
      case .small: 0
      case .medium: 1
      case .large: 2
      }
    }
  }

  @MainActor
  func testSyntheticWidgets() throws {
    let app = try launchOnFreshSimulator(
      .light, arguments: ["-bottleVolumeUnit", "milliliters"],
      gate: "FRESH_WIDGET_SIMULATOR")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    enableStoredEstimate(in: app)
    XCUIDevice.shared.press(.home)
    assertNoWidget(on: springboard)

    app.activate()
    let seedStart = Date()
    seedJournal(app)
    app.buttons["stopNursing"].tap()
    assertSaved("Feed saved on this iPhone", in: app)
    tapWhenEnabled(app.buttons["logDiaper"])
    tapWhenEnabled(app.buttons["Wet"])
    assertSaved("Wet diaper saved on this iPhone", in: app)
    app.buttons["logBottle"].tap()
    app.buttons["amountChip120"].tap()
    app.buttons["saveBottle"].tap()
    assertSaved("Bottle saved on this iPhone", in: app)
    let around = try expectedEstimate(in: app)
    XCUIDevice.shared.press(.home)

    // WidgetKit may coalesce rapid saves. Capture every family before changing the journal.
    for size in HomeSize.allCases.reversed() {
      try addHomeWidget(size, on: springboard)
      try capture(size, around: around, on: springboard, since: seedStart)
      if size != .small { try removeWidget(showing: "Last feed", on: springboard) }
    }

    app.terminate()
    app.launchArguments = ["-nightPalette", "off", "-bottleVolumeUnit", "fluidOunces"]
    app.launch()
    tapWhenEnabled(app.buttons["logNursing"])
    tapWhenEnabled(app.buttons["Left"])
    assertSaved("Feed saved on this iPhone", in: app)
    for size in HomeSize.allCases {
      app.tabBars.buttons["Timeline"].tap()
      XCTAssertTrue(app.navigationBars["Timeline"].waitForExistence(timeout: 10))
      XCUIDevice.shared.press(.home)
      if size != .small {
        try removeWidget(showing: "Feed started", on: springboard)
        try addHomeWidget(size, on: springboard)
      }
      try capture(size, around: nil, totalsUnit: "fl oz", on: springboard, since: seedStart)
      section("Feed started", on: springboard).tap()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
      XCTAssertTrue(
        app.tabBars.buttons["Today"].wait(for: \.isSelected, toEqual: true, timeout: 10),
        "Widget tap must leave Timeline")
    }
    try assertPracticeWidget(in: app, on: springboard)
  }

  @MainActor
  private func enableStoredEstimate(in app: XCUIApplication) {
    let settings = app.buttons["settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let enabled = app.switches["estimateEnabled"]
    XCTAssertTrue(enabled.waitForExistence(timeout: 10))
    let interval = app.buttons["feedInterval"]
    if !interval.exists { enabled.tap() }
    interval.tap()
    app.buttons["2 h 30 min"].tap()
    app.buttons["settingsDone"].tap()
    app.terminate()
    app.launch()
  }

  @MainActor
  private func expectedEstimate(in app: XCUIApplication) throws -> String {
    let estimate = element("nextFeedEstimate", in: app)
    XCTAssertTrue(estimate.waitForExistence(timeout: 10))
    let text = estimate.label
    XCTAssertTrue(text.contains("Every 2 h 30 min, from your setting"), text)
    let time = try XCTUnwrap(
      text.range(of: #"around \d{1,2}:\d{2}(?:\s*[AP]M)?"#, options: .regularExpression))
    return String(text[time]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  @MainActor
  private func assertPracticeWidget(
    in app: XCUIApplication, on springboard: XCUIApplication
  ) throws {
    XCUIDevice.shared.press(.home)
    try requireVisible(
      section("Feed started", on: springboard), "installed running widget",
      on: springboard, family: "large")
    let pageControl = springboard.pageIndicators["Page control"]
    let widgetPage = try XCTUnwrap(pageControl.value as? String)
    app.terminate()
    app.launchArguments += ["-syncPractice", "fake"]
    app.launch()
    let timeline = app.tabBars.buttons["Timeline"]
    XCTAssertTrue(timeline.waitForExistence(timeout: 10))
    timeline.tap()
    XCTAssertTrue(
      element("syncSummary", in: app).waitForExistence(timeout: 10), "Expected Practice")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(pageControl.waitForExistence(timeout: 10))
    for _ in 0..<3 {
      let currentPage = try XCTUnwrap(pageControl.value as? String)
      if currentPage == widgetPage { break }
      if currentPage.compare(widgetPage, options: .numeric) == .orderedDescending {
        springboard.swipeRight()
      } else {
        springboard.swipeLeft()
      }
      settle()
    }
    XCTAssertEqual(pageControl.value as? String, widgetPage)
    let practice = section("Changelog · Practice", on: springboard)
    _ = practice.waitForExistence(timeout: 60)
    try requireVisible(
      practice, "Practice label after mode switch", on: springboard,
      family: "large", wait: false)
    try requireVisible(
      section("No entries yet.", on: springboard), "empty practice widget",
      on: springboard, family: "large")
    let rows = [
      "Feed started", "Last feed", "Diaper", "Next feed estimate", "Recent entries", "by bottle",
    ]
    for row in rows {
      XCTAssertFalse(section(row, on: springboard).exists, row)
    }
  }

  /// Let SpringBoard finish redrawing after an editor, appearance, or screen change.
  @MainActor
  private func settle() {
    _ = XCTWaiter.wait(for: [XCTestExpectation(description: "redraw")], timeout: 2)
  }

  @MainActor
  private func assertNoWidget(on springboard: XCUIApplication) {
    XCTAssertFalse(label("Care times", on: springboard).exists, "Care times already placed")
    XCTAssertFalse(section("Diaper", on: springboard).exists, "Care times already shows data")
    XCTAssertFalse(emptyWidget(on: springboard).exists, "Care times already placed without data")
  }

  @MainActor
  private func addHomeWidget(_ size: HomeSize, on springboard: XCUIApplication) throws {
    springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
      .press(forDuration: 1.5)
    let done = label("Done", on: springboard)
    _ = done.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(done, "Done", on: springboard, family: "home", wait: false)
    let addWidget = label("Add Widget", on: springboard)
    try openMenu("Edit", revealing: addWidget, step: "Add Widget", on: springboard, family: "home")
    addWidget.tap()
    let search = springboard.searchFields.firstMatch
    try requireVisible(search, "widget gallery search", on: springboard, family: "home")
    search.tap()
    search.typeText("Changelog")
    try tapGalleryResult(on: springboard, family: "home")
    let add = label("Add Widget", on: springboard)
    try requireVisible(add, "widget size chooser", on: springboard, family: size.rawValue)
    let right = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
    let left = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    for _ in 0..<size.galleryPage {
      right.press(forDuration: 0.05, thenDragTo: left)
      settle()
    }
    try tap("Add Widget", on: springboard, family: "home")
    try tap("Done", on: springboard, family: "home")
  }

  @MainActor
  private func removeWidget(showing heading: String, on springboard: XCUIApplication) throws {
    let widget = section(heading, on: springboard)
    widget.press(forDuration: 1.5)
    try tap("Remove Widget", on: springboard, family: "home")
    try tap("Remove", on: springboard, family: "home")
    XCTAssertTrue(widget.waitForNonExistence(timeout: 10))
  }

  @MainActor
  private func capture(
    _ size: HomeSize, around: String?, totalsUnit: String = "mL",
    on springboard: XCUIApplication, since seedStart: Date
  ) throws {
    let running = around == nil
    let feed = section(running ? "Feed started" : "Last feed", on: springboard)
    let diaper = section("Diaper", on: springboard)
    // WidgetKit can coalesce reloads after the journal save.
    _ = feed.waitForExistence(timeout: 60)
    try requireVisible(feed, "current feed", on: springboard, family: size.rawValue, wait: false)
    try requireVisible(diaper, "current diaper", on: springboard, family: size.rawValue)
    let recent = section("Recent entries", on: springboard)
    XCTAssertEqual(recent.exists, size == .large, "Wrong widget gallery page")
    let estimate = section("Next feed estimate", on: springboard)
    if size != .small {
      XCTAssertTrue(feed.label.contains(running ? "Nursing, left" : "120 mL"), feed.label)
    }
    // Must see the fresh journal, not the gallery fixture. SpringBoard can flatten sections.
    let age = try XCTUnwrap(diaper.label.firstMatch(of: /\b(just now|(\d+) min ago)\b/))
    let minutes = try XCTUnwrap(Int(age.2 ?? "0"))
    XCTAssertLessThanOrEqual(minutes, min(44, Int(Date().timeIntervalSince(seedStart) / 60) + 1))
    let seconds = #"(?i)\b\d+\s*s(ec(ond)?s?)?\b"#
    for text in [feed.label, diaper.label] {
      XCTAssertNil(text.range(of: seconds, options: .regularExpression), text)
    }
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      XCTAssertFalse(section("Practice", on: springboard).exists, "Expected the real journal")
      if size == .large {
        let totals = section("by bottle", on: springboard)
        try requireVisible(totals, "Today totals", on: springboard, family: size.rawValue)
        let summary = totals.label
        XCTAssertTrue(summary.contains("\(totalsUnit) by bottle;"), summary)
        XCTAssertNotNil(summary.firstMatch(of: /; \d+ wet · \d+ dirty/), summary)
        try requireVisible(recent, "recent entries", on: springboard, family: size.rawValue)
        let recentLabel = recent.label
        let heading = try XCTUnwrap(
          recentLabel.range(of: "Recent entries", options: .caseInsensitive))
        let times = recentLabel[heading.upperBound...].matches(of: /\b\d{1,2}:\d{2}\b/)
        XCTAssertEqual(times.count, 5, recentLabel)
      }
      if let around, size != .small {
        try requireVisible(estimate, "next feed estimate", on: springboard, family: size.rawValue)
        let text = estimate.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(text.contains(around), "\(text) does not match Today: \(around)")
      } else {
        XCTAssertFalse(estimate.exists, "Unexpected estimate row")
      }
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "widget-home-\(size.rawValue)-\(running ? "running" : "idle")-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

}

extension WidgetScreenshotTests {
  @MainActor
  private func section(_ title: String, on springboard: XCUIApplication) -> XCUIElement {
    springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
  }

  @MainActor
  private func emptyWidget(on springboard: XCUIApplication) -> XCUIElement {
    let predicate = NSPredicate(
      format: "label CONTAINS %@ OR label CONTAINS %@", "No entries yet.", "Unavailable")
    return springboard.descendants(matching: .any).matching(predicate).firstMatch
  }

  @MainActor
  private func label(_ name: String, on springboard: XCUIApplication) -> XCUIElement {
    let pattern = "\\s*\(NSRegularExpression.escapedPattern(for: name))\\s*"
    return springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label MATCHES %@", pattern)).firstMatch
  }

  @MainActor
  private func tapGalleryResult(on springboard: XCUIApplication, family: String) throws {
    let result = springboard.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Changelog", "Care times")
    )
    _ = result.firstMatch.waitForExistence(timeout: 10)
    let visible = result.allElementsBoundByIndex.first(where: \.isHittable) ?? result.firstMatch
    try requireVisible(
      visible, "Changelog / Care times gallery result", on: springboard, family: family, wait: false
    )
    visible.tap()
  }

  @MainActor
  private func openMenu(
    _ name: String, revealing destination: XCUIElement, step: String,
    on springboard: XCUIApplication, family: String
  ) throws {
    let trigger = label(name, on: springboard)
    _ = trigger.wait(for: \.isHittable, toEqual: true, timeout: 10)
    try requireVisible(trigger, name, on: springboard, family: family, wait: false)
    settle()
    for _ in 0..<3 {
      if destination.exists { break }
      guard trigger.exists, trigger.isHittable else { break }
      trigger.tap()
      if destination.waitForExistence(timeout: 5) { break }
    }
    try requireVisible(destination, step, on: springboard, family: family, wait: false)
  }

  @MainActor
  private func tap(_ name: String, on springboard: XCUIApplication, family: String) throws {
    let element = label(name, on: springboard)
    try requireVisible(element, name, on: springboard, family: family)
    element.tap()
  }

  @MainActor
  private func requireVisible(
    _ element: XCUIElement, _ step: String, on springboard: XCUIApplication, family: String,
    wait: Bool = true
  ) throws {
    let exists = wait ? element.waitForExistence(timeout: 10) : element.exists
    guard exists, element.isHittable else {
      let message = "Could not place \(family): \(step)\n\(springboard.debugDescription)"
      XCTFail(message)
      throw CocoaError(.featureUnsupported)
    }
  }
}
