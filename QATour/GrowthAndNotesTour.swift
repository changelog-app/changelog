import XCTest

extension QATourTests {
  @MainActor
  func growthAndNotes() {
    launch(
      mode,
      arguments: [
        "-qaJournal", UUID().uuidString, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ])
    metricGrowth()
    guard mode != .ax5 else { return }
    timelineAddMenu()
    imperialGrowth()
    notes()
  }

  @MainActor
  private var addMeasurement: XCUIElement { app.buttons["addMeasurement"] }

  @MainActor
  private var metricRow: XCUIElement { row("growthRow", labeled: "Weight 3.6 kg, Length 52 cm") }

  @MainActor
  private func metricGrowth() {
    step("growth-open", flow: "growth") {
      app.tabBars.buttons["Growth"].tap()
      XCTAssertTrue(app.navigationBars["Growth"].waitForExistence(timeout: 10))
      XCTAssertTrue(addMeasurement.waitForExistence(timeout: 10))
      XCTAssertTrue(app.staticTexts["No measurements yet."].waitForExistence(timeout: 10))
    }
    captureEditor("measurement-editor", flow: "growth") {
      try openEditor(addMeasurement, title: "Add measurement")
      try setUnits("Metric")
      try fill("measurementWeight", label: "Weight (kg)", with: "3.6")
      try fill("measurementLength", label: "Length (cm)", with: "52")
    }
    step(
      "measurement-save", flow: "growth", restore: { self.closeEditor() },
      {
        try saveEditor("Add measurement")
        assertSaved("Measurement saved on this iPhone")
        XCTAssertTrue(metricRow.waitForExistence(timeout: 10))
      })
    step("growth-list", flow: "growth") {
      let first = app.buttons.matching(identifier: "growthRow").firstMatch
      try require(first.waitForExistence(timeout: 10), "Growth list has no measurement")
      XCTAssertEqual(first.label, "Weight 3.6 kg, Length 52 cm")
      XCTAssertTrue(first.isHittable)
    }
  }

  @MainActor
  private func timelineAddMenu() {
    step(
      "timeline-add-menu", flow: "timeline", restore: { self.dismissAddMenu() },
      {
        app.tabBars.buttons["Timeline"].tap()
        try openAddMenu()
        XCTAssertTrue(app.buttons["Add note"].isHittable)
        XCTAssertTrue(app.buttons["Add measurement"].isHittable)
      })
  }

  @MainActor
  private func imperialGrowth() {
    captureEditor(
      "measurement-imperial-editor", flow: "growth", cleanup: { self.restoreMetric() },
      {
        try openAddMenu()
        try openEditor(app.buttons["Add measurement"], title: "Add measurement")
        try setUnits("Imperial")
        try fill("measurementWeight", label: "Weight (lb)", with: "8.5")
      })
    step(
      "measurement-imperial", flow: "growth", restore: { self.restoreMetric() },
      {
        try saveEditor("Add measurement")
        assertSaved("Measurement saved on this iPhone")
        app.tabBars.buttons["Growth"].tap()
        let imperial = row("growthRow", labeled: "Weight 8.5 lb")
        let converted = row("growthRow", labeled: "Weight 7.937 lb, Length 20.47 in")
        XCTAssertTrue(imperial.waitForExistence(timeout: 10))
        XCTAssertTrue(
          converted.waitForExistence(timeout: 10), "Metric entry did not convert for display")
      })
  }

  @MainActor
  private func notes() {
    let original = "Synthetic tour note"
    let edited = "\(original) edited"
    let originalRow = row("timelineRow", labeled: "Note: \(original)")
    let editedRow = row("timelineRow", labeled: "Note: \(edited)")
    captureEditor("note-editor", flow: "note") {
      app.tabBars.buttons["Today"].tap()
      try openEditor(app.buttons["addNote"], title: "Add note")
      XCTAssertFalse(app.buttons["entrySave"].isEnabled)
      try fill("noteText", with: original)
    }
    step(
      "note-save", flow: "note", restore: { self.closeEditor() },
      {
        try saveEditor("Add note")
        // One equality wait, no label re-reads of the 4 s banner (flake sweep 2026-12-17). Equality also
        // proves the banner does not repeat the note text.
        let banner = app.staticTexts.matching(identifier: "savedBanner")
          .matching(NSPredicate(format: "label == %@", "Note saved on this iPhone")).firstMatch
        try require(
          banner.waitForExistence(timeout: 10), "Note save banner missing or echoes the note")
      })
    step(
      "note-edit", flow: "note", restore: { self.closeEditor() },
      {
        app.tabBars.buttons["Timeline"].tap()
        try openEditor(originalRow, title: "Edit note")
        try fill("noteText", with: edited)
        try saveEditor("Edit note")
        XCTAssertTrue(editedRow.waitForExistence(timeout: 10))
        XCTAssertTrue(originalRow.waitForNonExistence(timeout: 5))
      })
    step(
      "note-delete", flow: "note", restore: { self.closeEditor() },
      {
        try openEditor(editedRow, title: "Edit note")
        try tap(app.buttons["entryDelete"])
        try tap(app.buttons["Remove from timeline"])
        XCTAssertTrue(editedRow.waitForNonExistence(timeout: 10), "Deleted note still appears")
        XCTAssertTrue(app.buttons["entryUndo"].waitForExistence(timeout: 10))
      })
    app.tabBars.buttons["Today"].tap()
  }

  @MainActor
  private func captureEditor(
    _ id: String, flow: String, cleanup: (@MainActor () -> Void)? = nil,
    _ fill: @MainActor () throws -> Void
  ) {
    var ready = false
    step(
      id, flow: flow,
      restore: {
        if !ready {
          if let cleanup { cleanup() } else { self.closeEditor() }
        }
      },
      {
        try fill()
        ready = true
      })
  }

  @MainActor
  private func row(_ id: String, labeled label: String) -> XCUIElement {
    app.buttons.matching(identifier: id)
      .matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  @MainActor
  private func openEditor(_ control: XCUIElement, title: String) throws {
    try tap(control)
    try require(app.navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open")
  }

  @MainActor
  private func saveEditor(_ title: String) throws {
    try require(app.navigationBars[title].exists, "\(title) is not open")
    try tap(app.buttons["entrySave"])
    try require(
      app.navigationBars[title].waitForNonExistence(timeout: 10), "\(title) did not close")
  }

  @MainActor
  private func fill(_ id: String, label: String? = nil, with value: String) throws {
    let field = element(id)
    try tap(field)
    if let label { try require(field.label == label, "Expected \(label), got \(field.label)") }
    replace(field, with: value)
    try require(field.value as? String == value, "\(id) did not contain the sample value")
  }

  @MainActor
  private func setUnits(_ units: String) throws {
    let picker = app.segmentedControls["measurementUnits"]
    let choice = picker.buttons[units]
    try tap(choice)
    try require(choice.isSelected, "\(units) was not selected")
  }

  @MainActor
  private func openAddMenu() throws {
    let measurement = app.buttons["Add measurement"]
    if !measurement.isHittable { try tap(app.buttons["addEntry"]) }
    try require(
      measurement.waitForExistence(timeout: 5) && measurement.isHittable, "Add entry menu is closed"
    )
  }

  @MainActor
  private func dismissAddMenu() {
    guard app.tabBars.buttons["Timeline"].isSelected else { return }
    let measurement = app.buttons["Add measurement"]
    if measurement.exists && measurement.isHittable {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
      XCTAssertTrue(measurement.waitForNonExistence(timeout: 5), "Add entry menu did not dismiss")
    }
  }

  @MainActor
  private func restoreMetric() {
    closeEditor()
    dismissAddMenu()
    do {
      try tap(app.tabBars.buttons["Growth"])
      try openEditor(addMeasurement, title: "Add measurement")
      try setUnits("Metric")
    } catch {
      XCTFail("Could not restore metric units: \(error)")
    }
    closeEditor()
  }

  @MainActor
  private func tap(_ control: XCUIElement) throws {
    if !control.isHittable {
      try require(app.scrollViews.firstMatch.exists, "Control not visible: \(control)")
      press(control)
    } else {
      try require(control.isEnabled, "Control disabled: \(control)")
      control.tap()
    }
  }

  private struct TourFailure: Error, CustomStringConvertible {
    let description: String
  }

  private func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw TourFailure(description: message) }
  }
}
