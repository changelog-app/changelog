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
    timelineLogPicker()
    imperialGrowth()
    displayUnits()
    if mode != .ax5 { notes() }
  }

  @MainActor
  private var addMeasurement: XCUIElement { app.buttons["addMeasurement"] }

  @MainActor
  private var inputPicker: XCUIElement { element("measurementUnits") }

  @MainActor
  private func metricGrowth() {
    step("growth-open", flow: "growth") {
      app.tabBars.buttons["Trends"].tap()
      XCTAssertTrue(app.navigationBars["Trends"].waitForExistence(timeout: 10))
      try tap(app.buttons["Growth"])
      XCTAssertTrue(addMeasurement.waitForExistence(timeout: 10))
      let headline = element("trendsHeadline")
      XCTAssertTrue(headline.waitForExistence(timeout: 10))
      XCTAssertTrue(headline.label.hasPrefix("No readings"), headline.label)
    }
    captureEditor("measurement-editor", flow: "growth") {
      try openEditor(addMeasurement, title: "Growth")
      XCTAssertTrue(inputPicker.buttons["Metric"].isSelected)
      try openRow("weight")
      try fill("measurementWeight", label: "Weight", with: "4200")
    }
    step(
      "measurement-save", flow: "growth", restore: { self.closeEditor() },
      {
        try saveEditor("Growth")
        assertSaved("Measurement saved")
        try reveal(row("trendsRow", labeled: "Weight 4.2 kilograms"))
      })
  }

  @MainActor
  private func timelineLogPicker() {
    step(
      "timeline-log-picker", flow: "timeline", restore: { self.dismissLogPicker() },
      {
        app.showEntries()
        try openTimelineLogPicker()
        for kind in ["bottle", "diaper", "nursing", "pump", "growth", "note"] {
          XCTAssertTrue(app.buttons["logPicker.\(kind)"].exists, "Missing tile: \(kind)")
        }
      })
  }

  @MainActor
  private func imperialGrowth() {
    captureEditor("measurement-imperial-editor", flow: "growth") {
      try openTimelineLogPicker()
      try openEditor(app.buttons["logPicker.growth"], title: "Growth")
      XCTAssertTrue(inputPicker.buttons["Metric"].isSelected)
      try tap(inputPicker.buttons["Imperial"])
      try openRow("weight")
      try fill("measurementPounds", label: "Pounds", with: "21")
      try fill("measurementOunces", label: "Ounces", with: "0")
      try openRow("length")
      try fill("measurementLength", label: "Length", with: "9.5")
    }
    step(
      "measurement-imperial", flow: "growth", restore: { self.closeEditor() },
      {
        try saveEditor("Growth")
        assertSaved("Measurement saved")
        try checkRows("timelineRow", metric: true)
      })
  }

  @MainActor
  private func displayUnits() {
    step("growth-list", flow: "growth") {
      try tap(app.tabBars.buttons["Trends"])
      try checkRows("trendsRow", metric: true)
      try checkInputDefault("Metric")
    }
    step("growth-list-imperial", flow: "growth") {
      try chooseGrowthUnits("Pounds and inches")
      try tap(app.tabBars.buttons["Trends"])
      try checkRows("trendsRow", metric: false)
      try checkInputDefault("Imperial")
    }
    step("timeline-growth-imperial", flow: "growth") {
      app.showEntries()
      try checkRows("timelineRow", metric: false)
    }
    step("timeline-growth-metric", flow: "growth") {
      try chooseGrowthUnits("Kilograms and centimeters")
      try tap(app.tabBars.buttons["Trends"])
      try checkRows("trendsRow", metric: true)
      app.showEntries()
      try checkRows("timelineRow", metric: true)
    }
  }

  @MainActor
  private func checkInputDefault(_ units: String) throws {
    try openEditor(addMeasurement, title: "Growth")
    defer { closeEditor() }
    try require(inputPicker.buttons[units].isSelected, "Input picker did not default to \(units)")
    try tap(app.buttons["Cancel"])
    try require(
      app.navigationBars["Growth"].waitForNonExistence(timeout: 10), "Editor did not close"
    )
  }

  @MainActor
  private func checkRows(_ id: String, metric: Bool) throws {
    let labels =
      metric
      ? ["Weight 4.2 kilograms", "Weight 9.53 kilograms, Length 24.13 centimeters"]
      : ["Weight 9 pounds 4.2 ounces", "Weight 21 pounds 0 ounces, Length 9.5 inches"]
    for label in labels { try reveal(row(id, labeled: label)) }
  }

  /// Rows far below the chart load only when scrolled to.
  @MainActor
  private func reveal(_ row: XCUIElement) throws {
    var found = row.waitForExistence(timeout: 10)
    for _ in 0..<8 where !found {
      app.journalScroll.swipeUp()
      found = row.waitForExistence(timeout: 1)
    }
    try require(found, "Row missing: \(row)")
  }

  @MainActor
  private func chooseGrowthUnits(_ units: String) throws {
    try tap(app.tabBars.buttons["Today"])
    try tap(app.buttons["settings"])
    let choice = app.buttons[units]
    let scroll = app.scrollViews["settingsScroll"]
    try require(scroll.waitForExistence(timeout: 10), "Settings did not open")
    for _ in 0..<12 where !choice.isHittable { scroll.swipeUp() }
    try tap(choice)
    try tap(app.buttons["settingsDone"])
  }

  @MainActor
  private func notes() {
    let original = "Synthetic tour note"
    let edited = "\(original) edited"
    let originalRow = row("timelineRow", labeled: "Note: \(original)")
    let editedRow = row("timelineRow", labeled: "Note: \(edited)")
    captureEditor("note-editor", flow: "note") {
      app.tabBars.buttons["Today"].tap()
      try tap(app.buttons["logAnything"])
      let note = app.buttons["logPicker.note"]
      try require(note.waitForExistence(timeout: 10), "Note tile did not open")
      try openEditor(note, title: "Note")
      XCTAssertFalse(app.buttons["entrySave"].isEnabled)
      try fill("noteText", with: original)
    }
    step(
      "note-save", flow: "note", restore: { self.closeEditor() },
      {
        try saveEditor("Note")
        // One equality wait, no label re-reads of the 4 s banner (flake sweep 2026-12-17). Equality also
        // proves the banner does not repeat the note text.
        let banner = app.staticTexts.matching(identifier: "savedBanner")
          .matching(NSPredicate(format: "label == %@", "Note saved")).firstMatch
        try require(
          banner.waitForExistence(timeout: 10), "Note save banner missing or echoes the note")
      })
    step(
      "note-edit", flow: "note", restore: { self.closeEditor() },
      {
        app.showEntries()
        try openEditor(originalRow, title: "Edit note")
        try fill("noteText", with: edited)
        try saveEditor("Edit note", with: "entryDone")
        XCTAssertTrue(editedRow.waitForExistence(timeout: 10))
        XCTAssertTrue(originalRow.waitForNonExistence(timeout: 5))
      })
    step(
      "note-delete", flow: "note", restore: { self.closeEditor() },
      {
        try openEditor(editedRow, title: "Edit note")
        try tap(app.buttons["entryDelete"])
        XCTAssertTrue(editedRow.waitForNonExistence(timeout: 10), "Deleted note still appears")
        XCTAssertTrue(app.buttons["entryUndo"].waitForExistence(timeout: 10))
      })
    app.tabBars.buttons["Today"].tap()
  }

  @MainActor
  private func captureEditor(
    _ id: String, flow: String,
    _ fill: @MainActor () throws -> Void
  ) {
    var ready = false
    step(
      id, flow: flow,
      restore: {
        if !ready { self.closeEditor() }
      },
      {
        try fill()
        ready = true
      })
  }

  @MainActor
  private func row(_ id: String, labeled label: String) -> XCUIElement {
    // Trends rows begin with their date and end each measurement with a period.
    let trends = id == "trendsRow"
    let text = trends ? " \(label.replacingOccurrences(of: ", ", with: ". "))." : label
    return app.buttons.matching(identifier: id)
      .matching(NSPredicate(format: trends ? "label ENDSWITH %@" : "label == %@", text)).firstMatch
  }

  @MainActor
  private func openEditor(_ control: XCUIElement, title: String) throws {
    try tap(control)
    try require(app.navigationBars[title].waitForExistence(timeout: 10), "\(title) did not open")
  }

  @MainActor
  private func saveEditor(_ title: String, with id: String = "entrySave") throws {
    try require(app.navigationBars[title].exists, "\(title) is not open")
    try tap(app.buttons[id])
    try require(
      app.navigationBars[title].waitForNonExistence(timeout: 10), "\(title) did not close")
  }

  /// The number is a field of its own only while its row is open.
  @MainActor
  private func openRow(_ kind: String) throws { try tap(element("growthRow.\(kind)")) }

  @MainActor
  private func fill(_ id: String, label: String? = nil, with value: String) throws {
    let field = element(id)
    try tap(field)
    if let label { try require(field.label == label, "Expected \(label), got \(field.label)") }
    replace(field, with: value)
    try require(field.value as? String == value, "\(id) did not contain the sample value")
  }

  @MainActor
  private func openTimelineLogPicker() throws {
    let measurement = app.buttons["logPicker.growth"]
    if !measurement.exists { try tap(app.buttons["logAnything"]) }
    try require(
      measurement.waitForExistence(timeout: 5), "Timeline log picker did not open"
    )
  }

  @MainActor
  private func dismissLogPicker() {
    let measurement = app.buttons["logPicker.growth"]
    let cancel = app.buttons["Cancel"].firstMatch
    if measurement.exists && cancel.isHittable {
      cancel.tap()
      XCTAssertTrue(
        measurement.waitForNonExistence(timeout: 5), "Timeline log picker did not dismiss")
    }
  }

  @MainActor
  private func tap(_ control: XCUIElement) throws {
    if !control.isHittable {
      try require(app.journalScroll.exists, "Control not visible: \(control)")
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
