import XCTest

extension QATourTests {
  @MainActor
  func logSheets() {
    let arguments = [
      "-qaJournal", UUID().uuidString, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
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
    checkWhenSheet("bottle", kind: "bottle", section: "When")
    if mode == .ax5 { return }
    checkWhenSheet("diaper", kind: "diaper", section: "When")
    checkWhenSheet("nursing-start", kind: "nursing", section: "Started")
    checkWhenSheet("nursing-past", kind: "nursing", section: "Ended", segment: "Past feed")
    checkWhenSheet("pump-start", kind: "pump", section: "Started")
    checkWhenSheet("pump-past", kind: "pump", section: "Ended", segment: "Past pump")
    for kind in ["Diaper", "Nursing"] {
      step("sheets-earlier-\(kind.lowercased())", flow: "log-sheets", restore: cancelLogOverlay) {
        try tapLogControl(app.buttons["log\(kind)"])
        try tapLogControl(app.buttons["menuEarlier"])
        let value = element("whenStepper")
        try expect(value.waitForExistence(timeout: 10), "Earlier did not open the \(kind) sheet")
        try expectTime(value, startsWith: "Now")
      }
    }
    if mode == .light { savePastFeed(arguments: arguments) }
  }

  @MainActor
  private func savePastFeed(arguments: [String]) {
    step("sheets-nursing-save", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.nursing"])
      try tapLogControl(app.buttons["Past feed"])
      for _ in 0..<3 { try tapLogControl(app.buttons["whenEarlier"]) }
      try expectTime(element("whenStepper"), startsWith: "15 minutes ago")
      try tapLogControl(app.buttons["saveFeed"])
      assertSaved("Feed saved")

      launch(mode, arguments: arguments)
      try tapLogControl(app.tabBars.buttons["Timeline"])
      let rows = app.buttons.matching(identifier: "timelineRow")
        .matching(NSPredicate(format: "label == %@", "Nursing, 10 min"))
      try expect(rows.firstMatch.waitForExistence(timeout: 10), "Past feed did not persist")
      XCTAssertEqual(rows.count, 1, "Past feed produced more than one Timeline row")
      XCTAssertFalse(app.buttons["stopNursing"].exists, "Past feed left a running timer")
    }
  }

  @MainActor
  private func checkWhenSheet(_ id: String, kind: String, section: String, segment: String? = nil) {
    step("sheets-\(id)", flow: "log-sheets", restore: cancelLogOverlay) {
      try openLogPicker()
      try tapLogControl(app.buttons["logPicker.\(kind)"])
      let value = element("whenStepper")
      try expect(value.waitForExistence(timeout: 10), "\(kind) sheet did not open")
      if let segment { try tapLogControl(app.buttons[segment]) }
      XCTAssertEqual(value.label, section)

      let earlier = app.buttons["whenEarlier"]
      let later = app.buttons["whenLater"]
      try expectTime(value, startsWith: "Now")
      try expect(later.exists, "Missing later button")
      XCTAssertFalse(later.isEnabled, "Can move into the future from Now")
      for _ in 0..<3 { try tapLogControl(earlier) }
      try expectTime(value, startsWith: "15 minutes ago")
      try tapLogControl(later)
      try expectTime(value, startsWith: "10 minutes ago")
      try tapLogControl(earlier)
      try tapLogControl(value)
      let wheel = app.pickerWheels.firstMatch
      try expect(wheel.waitForExistence(timeout: 10), "Inline time wheel did not open")
      if mode == .ax5 { try revealLogControl(wheel) }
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
    try revealLogControl(target)
    try expect(target.isEnabled, "Control disabled: \(target)")
    target.tap()
  }

  @MainActor
  private func revealLogControl(_ target: XCUIElement) throws {
    try expect(target.waitForExistence(timeout: 10), "Control missing: \(target)")
    guard !target.isHittable else { return }
    let scroll =
      app.scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    try expect(scroll.exists, "No scroll view for \(target)")
    for _ in 0..<5 where !target.isHittable { drag(scroll, from: 0.7, to: 0.3) }
    for _ in 0..<5 where !target.isHittable { drag(scroll, from: 0.3, to: 0.7) }
    try expect(target.isHittable, "Control not reachable: \(target)")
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
