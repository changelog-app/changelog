import UIKit
import XCTest

extension QuickLogScreenshotTests {
  static let note = "Quiet afternoon."
  private static let measurement = "Weight 4.2 kilograms"
  private static let convertedMeasurement = "Weight 9.53 kilograms, Length 24.13 centimeters"

  @MainActor
  func row(_ id: String, labeled label: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: id).matching(NSPredicate(format: "label == %@", label))
      .firstMatch
  }

  /// The number is a field of its own only while its row is open.
  @MainActor
  func typeGrowth(
    _ text: String, into field: String, of kind: String, in app: XCUIApplication
  ) {
    let number = app.textFields[field]
    if !number.exists { tapWhenEnabled(element("growthRow.\(kind)", in: app)) }
    XCTAssertTrue(number.waitForExistence(timeout: 10), field)
    typeFocused(text, into: number)
  }

  @MainActor
  func seedEntries(_ app: XCUIApplication) {
    let tabs = app.tabBars.buttons
    let trends = tabs["Trends"]
    XCTAssertTrue(trends.wait(for: \.isHittable, toEqual: true, timeout: 10))
    trends.tap()
    XCTAssertTrue(app.navigationBars["Trends"].waitForExistence(timeout: 10))
    tapWhenEnabled(app.buttons["Growth"])
    for (label, weightField, weightValue, lengthValue) in [
      (Self.measurement, "measurementWeight", "4200", nil as String?),
      (Self.convertedMeasurement, "measurementPounds", "21", "9.5"),
    ] {
      let measurement = row("trendsRow", labeled: label, in: app)
      app.buttons["addMeasurement"].tap()
      let save = app.buttons["entrySave"]
      XCTAssertFalse(save.isEnabled)
      if weightField == "measurementPounds" { tapWhenEnabled(app.buttons["Imperial"]) }
      typeGrowth(weightValue, into: weightField, of: "weight", in: app)
      if weightField == "measurementPounds" {
        // The last reading's 4.2 oz stay until typed over.
        let delete = String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3)
        typeGrowth(delete + "0", into: "measurementOunces", of: "weight", in: app)
      }
      if let lengthValue {
        typeGrowth(lengthValue, into: "measurementLength", of: "length", in: app)
      }
      save.tap()
      XCTAssertTrue(measurement.waitForExistence(timeout: 10))
    }

    app.showTop()
    XCTAssertTrue(app.buttons["logAnything"].waitForExistence(timeout: 10))
    let note = row("timelineRow", labeled: "Note: \(Self.note)", in: app)
    openNote(from: "logAnything", in: app)
    let save = app.buttons["entrySave"]
    XCTAssertFalse(save.isEnabled)
    let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
    typeFocused(Self.note, into: text)
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 10))
    waitForBannerToClear(app)
    revealRow(note, in: app)
    app.showTop()
  }

  @MainActor
  func exerciseTimelineNote(_ app: XCUIApplication) {
    let originalText = "Walk \(UInt32.random(in: 100_000_000...999_999_999))"
    let updated = "\(originalText) outside"
    openNote(from: "logAnything", in: app)
    let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
    typeFocused(originalText, into: text)
    let save = app.buttons["entrySave"]
    save.tap()
    assertSaved("Note saved", in: app)
    app.showEntries()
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
  func captureDayLineNearHour() throws {
    let arguments = [
      "-qaJournal", UUID().uuidString, "-qaDayLineFixture", "YES", "-qaDayLineNearHour", "YES",
      "-qaNow", "2025-12-15T06:05", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    let app = try launchOnFreshSimulator(arguments: arguments)
    XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: Self.busyTimeout))
    app.showEntries()
    let line = element("timelineDayLine", in: app)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(line.label.hasPrefix("Day line,"), "Capture must show the full-day axis")
    let scroll = app.timelineList
    var layout = try TodayLayout.settled(in: app)
    for _ in 0..<8 where !layout.viewport.contains(line.frame) {
      let above = line.frame.minY < layout.viewport.minY
      drag(scroll, from: above ? 0.48 : 0.65, to: above ? 0.6 : 0.48)
      layout = try TodayLayout.settled(in: app)
    }
    XCTAssertTrue(
      layout.viewport.contains(line.frame),
      "Day line must be fully visible: \(line.frame) in \(layout.viewport)")
    try shoot(app, scroll: scroll, named: "timeline-light-near-hour")
  }

  @MainActor
  func captureEntries(_ app: XCUIApplication) throws {
    app.showTop()
    XCTAssertTrue(app.buttons["runningFeed"].waitForExistence(timeout: 10))
    let scroll = app.timelineList
    let switchSide = app.buttons["switchSide"]
    for _ in 0..<4 where !switchSide.isHittable { drag(scroll, from: 0.7, to: 0.4) }
    XCTAssertTrue(switchSide.wait(for: \.isHittable, toEqual: true, timeout: 10))
    app.showEntries()
    // The native tab accessory can expose a visible button without a valid XCUI hit point.
    let tree = try app.snapshot()
    let stop = try XCTUnwrap(
      snapshotNode(tree) { $0.identifier == "stopNursing" && $0.elementType == .button })
    XCTAssertFalse(stop.frame.isEmpty)
    XCTAssertTrue(tree.frame.contains(stop.frame))
    try shoot(app, scroll: scroll, named: "timeline-light-1")
    try captureBottleEditor(app)
    for label in ["Note: \(Self.note)", Self.measurement] {
      revealRow(row("timelineRow", labeled: label, in: app), in: app)
    }
  }

  @MainActor
  private func captureBottleEditor(_ app: XCUIApplication) throws {
    let bottle = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Bottle, 120 milliliters")).firstMatch
    revealRow(bottle, in: app)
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
    app.showTop()
    tapWhenEnabled(app.buttons["logPump"])
    enterAmount("90", in: app, field: "pumpAmount")
    tapWhenEnabled(app.buttons["increaseDuration"])
    tapWhenEnabled(app.buttons["savePump"])
    assertSaved("Pump saved, 90 mL", in: app)
    waitForBannerToClear(app)
    app.showEntries()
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
}
