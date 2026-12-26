import XCTest

extension QATourTests {
  @MainActor
  func logSheets() {
    let arguments = logSheetArguments()
    launch(mode, arguments: arguments)
    let log = app.buttons["logAnything"]
    step("sheets-toolbar", flow: "log-sheets") {
      try expect(log.waitForExistence(timeout: 10), "Log toolbar button did not appear")
      XCTAssertEqual(log.label, "Log")
    }
    step("sheets-picker", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      for kind in ["bottle", "diaper", "nursing", "pump", "growth", "note"] {
        XCTAssertTrue(app.buttons["logPicker.\(kind)"].exists, "Missing tile: \(kind)")
      }
    }
    checkBottleSelection()
    checkWhenSheet("bottle", kind: "bottle", section: "When")
    checkWhenSheet("diaper", kind: "diaper", section: "When")
    checkWhenSheet("nursing-start", kind: "nursing", section: "Started")
    checkWhenSheet("nursing-past", kind: "nursing", section: "Ended", segment: "Past feed")
    checkWhenSheet("pump-start", kind: "pump", section: "Started")
    checkWhenSheet("pump-past", kind: "pump", section: "Ended", segment: "Past pump")
    if mode != .ax5 { captureWhenStates() }
    if mode == .ax5 { return }
    for kind in ["Diaper", "Nursing"] {
      step("sheets-menu-\(kind.lowercased())", flow: "log-sheets", audit: false) {
        try tapLogControl(app.buttons["log\(kind)"])
        let titles =
          kind == "Diaper" ? ["Wet", "Dirty", "Mixed"] : ["Left", "Right", "Both", "No side"]
        for title in titles {
          try expect(app.buttons[title].waitForExistence(timeout: 10), "Missing \(title) action")
        }
      }
      step("sheets-earlier-\(kind.lowercased())", flow: "log-sheets", restore: cancelLogOverlay) {
        let earlier = app.buttons["menuEarlier"]
        try tapLogControl(earlier.exists ? earlier : app.buttons["Earlier…"])
        let value = element("whenStepper")
        try expect(value.waitForExistence(timeout: 10), "Earlier did not open the \(kind) sheet")
        try expectTime(value, startsWith: "Now")
      }
    }
    if mode == .light {
      checkWhenLimit()
      savePastFeed(arguments: arguments)
      saveBackdatedLogs()
      savePickedClockTime()
    }
  }

  @MainActor
  private func checkBottleSelection() {
    step("sheets-bottle-selection", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.bottle"])
      let unit = app.buttons["Milliliters"]
      try tapLogControl(unit)
      XCTAssertTrue(unit.isSelected)
      let previous = app.buttons["amountChip60"]
      let choice = app.buttons["amountChip90"]
      try tapLogControl(previous)
      try tapLogControl(choice)
      XCTAssertFalse(previous.isSelected)
      XCTAssertTrue(choice.isSelected)
      XCTAssertEqual(choice.label, "90 milliliters")
      XCTAssertGreaterThanOrEqual(min(choice.frame.width, choice.frame.height), 44)
    }
  }

  private func logSheetArguments(at time: String = "14:26") -> [String] {
    [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-01-05T\(time)",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
  }

  @MainActor
  private func saveBackdatedLogs() {
    let cases = [
      ("Diaper", "Diaper, wet"), ("Bottle", "Bottle"), ("Pump", "Pump"),
    ]
    for (kind, label) in cases {
      let arguments = logSheetArguments(at: "14:26:37")
      step("sheets-\(kind.lowercased())-save", flow: "log-sheets", restore: cancelLogOverlay) {
        launch(mode, arguments: arguments)
        try openLogPicker()
        try tapLogControl(app.buttons["logPicker.\(kind.lowercased())"])
        if kind == "Pump" { try tapLogControl(app.buttons["Past pump"]) }
        try chooseFifteenMinutesAgo()
        try tapLogControl(app.buttons["save\(kind)"])
        if kind == "Diaper" {
          let saved = element("lastDiaper")
          try expect(
            saved.wait(for: \.label, toEqual: "Diaper, wet, 15 minutes ago", timeout: 10),
            "Today did not read 15 minutes immediately")
        }
        try verifySavedTime("2:11 PM", label: label, arguments: arguments)
      }
    }
  }

  @MainActor
  private func savePickedClockTime() {
    let arguments = logSheetArguments() + ["-qaLogAdvanceOnWheel", "5"]
    step("sheets-wheel-save", flow: "log-sheets", restore: cancelLogOverlay) {
      launch(mode, arguments: arguments)
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.bottle"])
      try chooseFifteenMinutesAgo()
      let time = element("whenStepper")
      try tapLogControl(time)
      let wheels = app.pickerWheels
      let minute = wheels.element(boundBy: 1)
      try revealLogControl(minute)
      minute.adjust(toPickerWheelValue: "12")
      try expectTime(time, startsWith: "19 minutes ago")
      try expect(
        normalizedTime(time.value).hasSuffix("2:12 PM"), "Clock did not stay at 2:12 PM: \(time)")
      try tapLogControl(app.buttons["saveBottle"])
      try verifySavedTime("2:12 PM", label: "Bottle", arguments: arguments)
    }
  }

  @MainActor
  private func chooseFifteenMinutesAgo() throws {
    for _ in 0..<3 { try tapLogControl(app.buttons["whenEarlier"]) }
    try expectTime(element("whenStepper"), startsWith: "15 minutes ago")
  }

  @MainActor
  private func verifySavedTime(_ time: String, label: String, arguments: [String]) throws {
    try expect(
      element("whenStepper").waitForNonExistence(timeout: 10), "\(label) did not dismiss")
    launch(mode, arguments: arguments)
    try tapLogControl(app.tabBars.buttons["Timeline"])
    let rows = app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "label == %@", label))
    let row = rows.firstMatch
    try expect(row.waitForExistence(timeout: 10), "\(label) did not persist")
    try expect(rows.count == 1, "Expected one \(label) row, found \(rows.count)")
    // An entry outside the fixed day would add a second day line.
    let days = app.descendants(matching: .any).matching(identifier: "timelineDayLine")
    try expect(days.count == 1, "\(label) saved on a different day than January 5")
    let actual = normalizedTime(row.value)
    try expect(
      actual == time || actual.hasPrefix("\(time). "), "Expected \(label) at \(time), got \(actual)"
    )
  }

  private func normalizedTime(_ value: Any?) -> String {
    (value as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  @MainActor
  private func savePastFeed(arguments: [String]) {
    step("sheets-nursing-save", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.nursing"])
      try tapLogControl(app.buttons["Past feed"])
      try chooseFifteenMinutesAgo()
      try tapLogControl(app.buttons["saveFeed"])
      assertSaved("Feed saved")

      launch(mode, arguments: arguments)
      try tapLogControl(app.tabBars.buttons["Timeline"])
      let rows = app.buttons.matching(identifier: "timelineRow")
        .matching(NSPredicate(format: "label == %@", "Nursing, 10 minutes"))
      try expect(rows.firstMatch.waitForExistence(timeout: 10), "Past feed did not persist")
      XCTAssertEqual(rows.count, 1, "Past feed produced more than one Timeline row")
      XCTAssertFalse(app.buttons["stopNursing"].exists, "Past feed left a running timer")
    }
  }
}

extension QATourTests {
  @MainActor
  private func checkWhenSheet(_ id: String, kind: String, section: String, segment: String? = nil) {
    step("sheets-\(id)", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.\(kind)"])
      let value = element("whenStepper")
      try expect(value.waitForExistence(timeout: 10), "\(kind) sheet did not open")
      if let segment { try tapLogControl(app.buttons[segment]) }
      XCTAssertEqual(value.label, section)
      if id == "diaper" || id == "nursing-start" {
        let title = id == "diaper" ? "Mixed" : "Both"
        let tile = app.buttons[title]
        try tapLogControl(tile)
        XCTAssertTrue(tile.isSelected)
      }

      let earlier = app.buttons["whenEarlier"]
      let later = app.buttons["whenLater"]
      try expectTime(value, startsWith: "Now")
      try expect(earlier.exists, "Missing earlier button")
      try expect(later.exists, "Missing later button")
      XCTAssertEqual(earlier.label, "5 minutes earlier")
      XCTAssertEqual(later.label, "5 minutes later")
      if mode == .ax5 {
        XCTAssertLessThan(earlier.frame.minY, later.frame.minY, "Minus should be above plus")
      } else {
        XCTAssertLessThan(earlier.frame.minX, later.frame.minX, "Minus should be left of plus")
      }
      XCTAssertFalse(later.isEnabled, "Can move into the future from Now")
      for _ in 0..<3 { try tapLogControl(earlier) }
      try expectTime(value, startsWith: "15 minutes ago")
      try tapLogControl(later)
      try expectTime(value, startsWith: "10 minutes ago")
      try tapLogControl(earlier)
      try expectTime(value, startsWith: "15 minutes ago")
      try tapLogControl(value)
      let wheel = app.pickerWheels.firstMatch
      try expect(wheel.waitForExistence(timeout: 10), "Inline time wheel did not open")
      if mode == .ax5 { try revealLogControl(wheel) }
    }
  }

  @MainActor
  private func captureWhenStates() {
    for (id, backdated) in [("sheets-when-now", false), ("sheets-when-15", true)] {
      step(id, flow: "log-sheets", restore: cancelLogOverlay) {
        try openLogPicker()
        try tapLogControl(app.buttons["logPicker.bottle"])
        let value = element("whenStepper")
        try revealLogControl(value)
        if backdated {
          try chooseFifteenMinutesAgo()
        } else {
          try expectTime(value, startsWith: "Now")
        }
        let later = app.buttons["whenLater"]
        try revealLogControl(later)
        XCTAssertEqual(later.isEnabled, backdated)
      }
    }
  }

  @MainActor
  private func checkWhenLimit() {
    step("sheets-when-limit", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.bottle"])
      let value = element("whenStepper")
      try tapLogControl(value)
      let minute = app.pickerWheels.element(boundBy: 1)
      try revealLogControl(minute)
      // At 2:26 PM, 2:27 PM resolves to yesterday, one minute inside the 24-hour window.
      minute.adjust(toPickerWheelValue: "27")
      try expectTime(value, startsWith: "23 hours 59 minutes ago")
      try tapLogControl(value)
      let reason = app.staticTexts["Choose a time within the last 24 hours."]
      try expect(reason.exists, "Missing 24-hour limit reason")
      let earlier = app.buttons["whenEarlier"]
      try expect(earlier.exists, "Missing earlier button at limit")
      XCTAssertFalse(earlier.isEnabled, "Can step past the 24-hour limit")
      try tapLogControl(app.buttons["whenLater"])
      try expectTime(value, startsWith: "23 hours 54 minutes ago")
    }
  }

  @MainActor
  private func openLogPicker() throws {
    try tapLogControl(app.buttons["logAnything"])
    try expect(
      app.buttons["logPicker.bottle"].waitForExistence(timeout: 10), "Log picker did not open")
  }

  @MainActor
  private func cancelLogOverlay() {
    let cancel = app.buttons["Cancel"].firstMatch
    if cancel.isHittable {
      cancel.tap()
      XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), "Log sheet did not dismiss")
    }
  }

  @MainActor
  private func tapLogControl(_ target: XCUIElement) throws {
    try expect(
      target.wait(for: \.isEnabled, toEqual: true, timeout: 10), "Control disabled: \(target)")
    try revealLogControl(target)
    target.tap()
  }

  @MainActor
  private func revealLogControl(_ target: XCUIElement) throws {
    try expect(target.waitForExistence(timeout: 10), "Control missing: \(target)")
    guard !target.isHittable else { return }
    let sheet = app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    let picker = app.scrollViews.containing(.button, identifier: "logPicker.bottle").firstMatch
    let scroll = sheet.exists ? sheet : picker
    try expect(scroll.exists, "No scroll view for \(target)")
    for _ in 0..<5 where !target.isHittable { dragLogSheet(scroll, from: 0.7, to: 0.3) }
    for _ in 0..<5 where !target.isHittable { dragLogSheet(scroll, from: 0.3, to: 0.7) }
    try expect(target.isHittable, "Control not reachable: \(target)")
  }

  @MainActor
  private func dragLogSheet(_ scroll: XCUIElement, from startY: CGFloat, to endY: CGFloat) {
    let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: startY))
    let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: endY))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  private func expectTime(_ element: XCUIElement, startsWith time: String) throws {
    let predicate = NSPredicate(format: "value BEGINSWITH %@", time)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    try expect(
      XCTWaiter.wait(for: [expectation], timeout: 5) == .completed, "Expected \(time): \(element)")
  }

  private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw LogSheetsFailure(description: message) }
  }

  private struct LogSheetsFailure: Error, CustomStringConvertible {
    let description: String
  }
}
