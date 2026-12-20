import UIKit
import XCTest

extension QuickLogScreenshotTests {
  private static let note = "Quiet afternoon."
  private static let measurement = "Weight 4.2 kg"
  private static let convertedMeasurement = "Weight 9.53 kg, Length 24.13 cm"

  @MainActor
  private func row(_ id: String, labeled label: String, in app: XCUIApplication) -> XCUIElement {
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
      if measurement.exists { continue }
      app.buttons["addMeasurement"].tap()
      let save = app.buttons["entrySave"]
      XCTAssertFalse(save.isEnabled)
      let choice = app.segmentedControls["measurementUnits"].buttons[units]
      if !choice.isSelected { choice.tap() }
      let weight = app.textFields["measurementWeight"]
      weight.tap()
      weight.typeText(weightValue)
      if let lengthValue {
        let length = app.textFields["measurementLength"]
        length.tap()
        length.typeText(lengthValue)
      }
      save.tap()
      XCTAssertTrue(measurement.waitForExistence(timeout: 10))
    }

    tapWhenEnabled(tabs["Timeline"])
    XCTAssertTrue(app.buttons["addEntry"].waitForExistence(timeout: 10))
    let note = row("timelineRow", labeled: "Note: \(Self.note)", in: app)
    // Appearance runs and retries share this simulator. Reuse an existing fixture, even offscreen.
    if !findRow(note, in: app) && !note.exists {
      tabs["Today"].tap()
      openNote(from: "logAnything", in: app)
      let save = app.buttons["entrySave"]
      XCTAssertFalse(save.isEnabled)
      let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
      text.tap()
      text.typeText(Self.note)
      XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
      save.tap()
      XCTAssertTrue(save.waitForNonExistence(timeout: 10))
      waitForBannerToClear(app)
      tapWhenEnabled(tabs["Timeline"])
      XCTAssertTrue(findRow(note, in: app))
    }
    tapWhenEnabled(tabs["Today"])
  }

  @MainActor
  func exerciseTimelineNote(_ app: XCUIApplication) {
    let originalText = "Walk \(UInt32.random(in: 100_000_000...999_999_999))"
    let updated = "\(originalText) outside"
    app.tabBars.buttons["Timeline"].tap()
    openNote(from: "addEntry", in: app)
    let text = app.descendants(matching: .any).matching(identifier: "noteText").firstMatch
    text.tap()
    text.typeText(originalText)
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
  private func openNote(from identifier: String, in app: XCUIApplication) {
    app.buttons[identifier].tap()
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
    let scroll = app.scrollViews.firstMatch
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
  func captureDayLineNearHour(_ palette: Palette, ax5: Bool = false) throws -> XCTAttachment {
    var arguments = [
      "-qaJournal", UUID().uuidString, "-qaDayLineFixture", "YES", "-qaDayLineNearHour", "YES",
      "-qaNow", "2025-12-15T06:05", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    if ax5 {
      arguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    let app = try launchOnFreshSimulator(palette, arguments: arguments)
    let timeline = app.tabBars.buttons["Timeline"]
    XCTAssertTrue(timeline.waitForExistence(timeout: Self.busyTimeout))
    timeline.tap()
    let line = element("timelineDayLine", in: app)
    XCTAssertTrue(line.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(line.label.hasPrefix("Day line,"), "Capture must show the full-day axis")
    if ax5 { XCTAssertGreaterThan(line.frame.height, 78) }
    let scroll = app.scrollViews.firstMatch
    var layout = try TodayLayout.settled(in: app)
    for _ in 0..<8 where !layout.viewport.contains(line.frame) {
      drag(scroll, from: 0.65, to: 0.48)
      layout = try TodayLayout.settled(in: app)
    }
    XCTAssertTrue(layout.viewport.contains(line.frame), "Day line must be fully visible")
    let mode = ax5 ? "ax" : palette.rawValue
    return try capture(app, scroll: scroll, named: "timeline-\(mode)-near-hour", palette: palette)
  }

  @MainActor
  func captureEntries(
    _ app: XCUIApplication, mode: String, palette: Palette
  ) throws -> [XCTAttachment] {
    let tabs = app.tabBars.buttons
    tabs["Timeline"].tap()
    let running = app.buttons.matching(identifier: "timelineRow").firstMatch
    XCTAssertTrue(running.waitForExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["Timeline"].exists)
    XCTAssertTrue(running.label.hasPrefix("Nursing"))
    let scroll = app.scrollViews.firstMatch
    let switchSide = app.buttons["switchSide"]
    for _ in 0..<4 where !switchSide.isHittable { drag(scroll, from: 0.7, to: 0.4) }
    XCTAssertTrue(switchSide.wait(for: \.isHittable, toEqual: true, timeout: 10))
    if mode != "ax" {
      // The native tab accessory can expose a visible button without a valid XCUI hit point.
      let tree = try app.snapshot()
      let stop = try XCTUnwrap(
        snapshotNode(tree) { $0.identifier == "stopNursing" && $0.elementType == .button })
      XCTAssertFalse(stop.frame.isEmpty)
      XCTAssertTrue(tree.frame.contains(stop.frame))
    }
    var shots = [
      try capture(
        app, scroll: scroll, named: "timeline-\(mode)-1", palette: palette, pinnedTray: mode == "ax"
      )
    ]
    for label in ["Note: \(Self.note)", Self.measurement] {
      let entry = row("timelineRow", labeled: label, in: app)
      if !visible(entry, in: scroll, app: app) {
        XCTAssertTrue(findRow(entry, in: app), label)
        let name = "timeline-\(mode)-\(shots.count + 1)"
        shots.append(
          try capture(app, scroll: scroll, named: name, palette: palette, pinnedTray: mode == "ax"))
      }
    }

    shots += try captureGrowthEntries(app, mode: mode, palette: palette)
    tabs["Today"].tap()
    return shots
  }

  @MainActor
  private func captureGrowthEntries(
    _ app: XCUIApplication, mode: String, palette: Palette
  ) throws -> [XCTAttachment] {
    app.tabBars.buttons["Growth"].tap()
    XCTAssertTrue(app.navigationBars["Growth"].exists)
    let measurement = row("growthRow", labeled: Self.convertedMeasurement, in: app)
    XCTAssertTrue(measurement.waitForExistence(timeout: 10))
    XCTAssertTrue(measurement.isHittable)
    let picker = app.segmentedControls["growthDisplayUnits"]
    XCTAssertTrue(picker.buttons["Metric"].isSelected)
    var shots = [
      try capture(
        app, scroll: app.scrollViews.firstMatch, named: "growth-\(mode)-1", palette: palette,
        pinnedTray: mode == "ax")
    ]
    if mode == "light" || mode == "night" {
      XCTAssertTrue(row("growthRow", labeled: Self.measurement, in: app).isHittable)
      picker.buttons["Imperial"].tap()
      for label in ["Weight 9.26 lb", "Weight 21 lb, Length 9.5 in"] {
        let entry = row("growthRow", labeled: label, in: app)
        XCTAssertTrue(entry.waitForExistence(timeout: 10) && entry.isHittable, label)
      }
      shots.append(
        try capture(
          app, scroll: app.scrollViews.firstMatch, named: "growth-\(mode)-2", palette: palette))
      picker.buttons["Metric"].tap()
    }
    return shots
  }
}
