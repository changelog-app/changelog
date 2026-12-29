import UIKit
import XCTest

extension QuickLogScreenshotTests {
  static let note = "Quiet afternoon."
  private static let measurement = "Weight 4.2 kg"
  private static let convertedMeasurement = "Weight 9.53 kg, Length 24.13 cm"

  @MainActor
  func row(_ id: String, labeled label: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: id).matching(NSPredicate(format: "label == %@", label))
      .firstMatch
  }

  @MainActor
  func seedEntries(_ app: XCUIApplication) {
    let tabs = app.tabBars.buttons
    let growth = tabs["Growth"]
    XCTAssertTrue(growth.wait(for: \.isHittable, toEqual: true, timeout: 10))
    growth.tap()
    XCTAssertTrue(app.navigationBars["Growth"].waitForExistence(timeout: 10))
    let metric = app.segmentedControls["growthDisplayUnits"].buttons["Metric"]
    XCTAssertTrue(metric.waitForExistence(timeout: 10))
    if !metric.isSelected { metric.tap() }
    for (label, units, weightValue, lengthValue) in [
      (Self.measurement, "Metric", "4.2", nil as String?),
      (Self.convertedMeasurement, "Imperial", "21", "9.5"),
    ] {
      let measurement = row("growthRow", labeled: label, in: app)
      app.buttons["addMeasurement"].tap()
      let save = app.buttons["entrySave"]
      XCTAssertFalse(save.isEnabled)
      let choice = app.segmentedControls["measurementUnits"].buttons[units]
      if !choice.isSelected { choice.tap() }
      typeFocused(weightValue, into: app.textFields["measurementWeight"])
      if let lengthValue {
        typeFocused(lengthValue, into: app.textFields["measurementLength"])
      }
      save.tap()
      XCTAssertTrue(measurement.waitForExistence(timeout: 10))
    }

    tapWhenEnabled(tabs["Timeline"])
    XCTAssertTrue(app.buttons["addEntry"].waitForExistence(timeout: 10))
    let note = row("timelineRow", labeled: "Note: \(Self.note)", in: app)
    openNote(from: "addEntry", in: app)
    let save = app.buttons["entrySave"]
    XCTAssertFalse(save.isEnabled)
    let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
    typeFocused(Self.note, into: text)
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    waitForBannerToClear(app)
    XCTAssertTrue(findRow(note, in: app))
    tapWhenEnabled(tabs["Today"])
  }

  @MainActor
  func exerciseTimelineNote(_ app: XCUIApplication) {
    let originalText = "Walk \(UInt32.random(in: 100_000_000...999_999_999))"
    let updated = "\(originalText) outside"
    app.tabBars.buttons["Timeline"].tap()
    openNote(from: "addEntry", in: app)
    let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
    typeFocused(originalText, into: text)
    let save = app.buttons["entrySave"]
    save.tap()
    assertSaved("Note saved", in: app)
    let original = row("timelineRow", labeled: "Note: \(originalText)", in: app)
    XCTAssertTrue(original.waitForExistence(timeout: 10))
    original.tap()
    text.tap()
    // Tap below the short note's last line to put the caret at the end.
    text.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
    text.typeText(" outside")
    XCTAssertEqual(text.value as? String, updated)
    save.tap()
    assertSaved("Changes saved", in: app)
    let edited = row("timelineRow", labeled: "Note: \(updated)", in: app)
    XCTAssertTrue(edited.waitForExistence(timeout: 10))
    edited.tap()
    app.buttons["entryDelete"].tap()
    app.buttons["Remove from timeline"].tap()
    assertSaved("Entry removed from Timeline", in: app)
    XCTAssertTrue(edited.waitForNonExistence(timeout: 10))
  }

  @MainActor
  func openNote(from identifier: String, in app: XCUIApplication) {
    tapWhenEnabled(app.buttons[identifier])
    let note = app.buttons["logPicker.note"]
    XCTAssertTrue(note.wait(for: \.isHittable, toEqual: true, timeout: 10))
    note.tap()
  }

  @MainActor
  private func visible(_ row: XCUIElement, in scroll: XCUIElement, app: XCUIApplication) -> Bool {
    row.exists && row.isHittable && scroll.frame.intersection(app.frame).contains(row.frame)
  }

  @MainActor
  private func findRow(_ row: XCUIElement, in app: XCUIApplication) -> Bool {
    let scroll = app.timelineList
    let rows = app.buttons.matching(identifier: "timelineRow")
    for _ in 0..<24 {
      if visible(row, in: scroll, app: app) { return true }
      let anchor = rows.allElementsBoundByIndex.first(where: \.isHittable)
      let previous = anchor?.frame
      drag(scroll, from: 0.7, to: 0.35)
      if let anchor, anchor.exists, previous == anchor.frame { break }
    }
    return visible(row, in: scroll, app: app)
  }

  @MainActor
  func captureDayLineNearHour() throws {
    let arguments = [
      "-qaJournal", UUID().uuidString, "-qaDayLineFixture", "YES", "-qaDayLineNearHour", "YES",
      "-qaNow", "2025-12-15T06:05", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    let app = try launchOnFreshSimulator(arguments: arguments)
    let timeline = app.tabBars.buttons["Timeline"]
    XCTAssertTrue(timeline.waitForExistence(timeout: Self.busyTimeout))
    timeline.tap()
    let line = element("timelineDayLine", in: app)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(line.label.hasPrefix("Day line,"), "Capture must show the full-day axis")
    let scroll = app.timelineList
    var layout = try TodayLayout.settled(in: app)
    for _ in 0..<8 where !layout.viewport.contains(line.frame) {
      drag(scroll, from: 0.65, to: 0.48)
      layout = try TodayLayout.settled(in: app)
    }
    XCTAssertTrue(layout.viewport.contains(line.frame), "Day line must be fully visible")
    try shoot(app, scroll: scroll, named: "timeline-light-near-hour")
  }

  @MainActor
  func captureEntries(_ app: XCUIApplication) throws {
    let tabs = app.tabBars.buttons
    tabs["Timeline"].tap()
    let running = app.buttons.matching(identifier: "timelineRow").firstMatch
    XCTAssertTrue(running.waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["Timeline"].exists)
    XCTAssertTrue(running.label.hasPrefix("Nursing"))
    let scroll = app.timelineList
    let switchSide = app.buttons["switchSide"]
    for _ in 0..<4 where !switchSide.isHittable { drag(scroll, from: 0.7, to: 0.4) }
    XCTAssertTrue(switchSide.wait(for: \.isHittable, toEqual: true, timeout: 10))
    // The native tab accessory can expose a visible button without a valid XCUI hit point.
    let tree = try app.snapshot()
    let stop = try XCTUnwrap(
      snapshotNode(tree) { $0.identifier == "stopNursing" && $0.elementType == .button })
    XCTAssertFalse(stop.frame.isEmpty)
    XCTAssertTrue(tree.frame.contains(stop.frame))
    try shoot(app, scroll: scroll, named: "timeline-light-1")
    try captureBottleEditor(app)
    var page = 1
    for label in ["Note: \(Self.note)", Self.measurement] {
      let entry = row("timelineRow", labeled: label, in: app)
      if !visible(entry, in: scroll, app: app) {
        XCTAssertTrue(findRow(entry, in: app), label)
        page += 1
        try shoot(app, scroll: scroll, named: "timeline-light-\(page)")
      }
    }

    try captureGrowthEntries(app)
  }

  @MainActor
  private func captureBottleEditor(_ app: XCUIApplication) throws {
    let bottle = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle, 120 milliliters")).firstMatch
    XCTAssertTrue(findRow(bottle, in: app), "Bottle row not reachable")
    bottle.tap()
    let editor = app.navigationBars["Edit entry"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(element("amountValue", in: app).value as? String, "120 milliliters")
    try shoot(app, named: "timeline-edit-bottle-light")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 10))
  }

  /// A saved pump with every field. Runs after the other Timeline pictures: its row would move them.
  @MainActor
  func capturePumpEditor(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.tabBars.buttons["Today"])
    tapWhenEnabled(app.buttons["logPump"])
    enterAmount("90", in: app, field: "pumpAmount")
    tapWhenEnabled(app.buttons["increaseDuration"])
    tapWhenEnabled(app.buttons["savePump"])
    assertSaved("Pump saved", in: app)
    waitForBannerToClear(app)
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let pump = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Pump, 90 milliliters")).firstMatch
    revealRow(pump, in: app)
    pump.tap()
    let editor = app.navigationBars["Edit entry"]
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(element("amountValue", in: app).value as? String, "90 milliliters")
    XCTAssertEqual(app.switches["Include duration"].firstMatch.value as? String, "1")
    XCTAssertFalse(app.switches["Pump has ended"].exists)
    try shoot(app, named: "timeline-edit-pump-light")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 10))
  }

  @MainActor
  private func captureGrowthEntries(_ app: XCUIApplication) throws {
    app.tabBars.buttons["Growth"].tap()
    XCTAssertTrue(app.navigationBars["Growth"].exists)
    let measurement = row("growthRow", labeled: Self.convertedMeasurement, in: app)
    XCTAssertTrue(measurement.waitForExistence(timeout: 10))
    XCTAssertTrue(measurement.isHittable)
    let picker = app.segmentedControls["growthDisplayUnits"]
    XCTAssertTrue(picker.buttons["Metric"].isSelected)
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "growth-light-1")
    XCTAssertTrue(row("growthRow", labeled: Self.measurement, in: app).isHittable)
    picker.buttons["Imperial"].tap()
    for label in ["Weight 9.26 lb", "Weight 21 lb, Length 9.5 in"] {
      let entry = row("growthRow", labeled: label, in: app)
      XCTAssertTrue(entry.waitForExistence(timeout: 10) && entry.isHittable, label)
    }
    try shoot(app, scroll: app.scrollViews.firstMatch, named: "growth-light-2")
    picker.buttons["Metric"].tap()
  }
}
