import XCTest

/// QA tour: every shipped flow on a fresh simulator with synthetic entries, as a tired
/// one-handed parent would use it. `scripts/qa-tour.sh` runs it once per mode: light, dark and
/// night run every flow; AX5 runs the main screens. Planned flows probe for their element and
/// record `skipped` until it ships, then `uncovered` until the feature PR adds steps here (AGENTS.md).
/// Bottle and pumping follow the #253 sheets (amount stepper, chips, milk type, pump amount).
/// Growth covers both unit systems in every mode; notes cover add, edit and delete.
final class QATourTests: TourCase {
  @MainActor
  func testTour() throws {
    let mode = try startTour()
    // PR evidence (owner 2026-12-18): ci-ios-screens runs only the flows a PR touches (scripts/ci_paths.py TOUR).
    if let only = ProcessInfo.processInfo.environment["QA_TOUR_FLOWS"], !only.isEmpty {
      for flow in only.split(separator: ",") {
        switch flow {
        case "caregivers": caregivers(at: mode)
        default: XCTFail("Unknown QA tour flow: \(flow)")
        }
      }
      return finishTour()
    }
    discardFailures(at: mode)
    launch(mode)
    if mode == .ax5 {
      home()
      nursingStart()
      pinnedControls()
      bottleSheet()
      growthAndNotes()
      caregivers(at: mode)
      captureSettings(mode)
      return finishTour()
    }
    home()
    bottle()
    nursing()
    diapers()
    privacy()
    timeline()
    pumping()
    growthAndNotes()
    backupSheets()
    if mode == .light {
      launch(.light)
      bottleOptions()
      nightAuto()
      estimate()
      planned()
      step("locked-control-center-and-action-button", flow: "controls") {
        let check = "docs/ARCHITECTURE.md#locked-device-check-for-controls"
        throw Skip(reason: "Locked iPhone required. See \(check).")
      }
      siri()
      nursingLastFeedOrder()
    }
    caregivers(at: mode)
    captureSettings(mode)
    finishTour()
  }

  @MainActor
  private func home() {
    step("home", flow: "quick-log") {
      XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 15), "Quick log did not open")
      XCTAssertTrue(app.navigationBars["Today"].exists || app.navigationBars["Tonight"].exists)
      try assertPalette(mode)
    }
  }

  @MainActor
  private var amount: XCUIElement { app.textFields["bottleAmount"] }
  @MainActor
  private var saveButton: XCUIElement { app.buttons["saveBottle"] }

  @MainActor
  private func bottleSheet() {
    step("bottle-sheet", flow: "bottle") {
      openBottle()
      app.buttons["Milliliters"].tap()
      typeAmount("120")
      XCTAssertEqual(amount.value as? String, "120")
    }
  }

  @MainActor
  private func bottle() {
    bottleSheet()
    step("bottle-save", flow: "bottle") {
      saveBottle()
      assertSaved("Bottle saved on this iPhone")
      let label = element("lastFeed").label
      XCTAssertNotNil(label.range(of: #"Logged .*Bottle, 120 "#, options: .regularExpression), label)
    }
    step("bottle-invalid", flow: "bottle", restore: { self.cancelSheet() }, {
      openBottle()
      typeAmount("0")
      let hint = app.staticTexts["Enter an amount greater than zero, or leave it blank."]
      XCTAssertTrue(hint.waitForExistence(timeout: 5), "Invalid amount hint missing")
      XCTAssertFalse(saveButton.isEnabled, "Save enabled for zero amount")
    })
    step("bottle-implausible", flow: "bottle", restore: cancelSheet) {
      openBottle()
      app.buttons["Milliliters"].tap()
      typeAmount("99999")
      let hint = app.staticTexts["Enter up to 500 mL, or leave it blank."]
      XCTAssertTrue(hint.waitForExistence(timeout: 5), "Over-limit amount hint missing")
      XCTAssertFalse(saveButton.isEnabled, "Save enabled for 99999 mL")
    }
    step("bottle-cover", flow: "privacy", audit: false, restore: { self.returnToSheet() }, {
      openBottle()
      typeAmount("75")
      coverApp(hiding: amount)
      XCTAssertFalse(app.navigationBars["Bottle"].exists, "Bottle title visible while inactive")
    })
  }

  @MainActor
  private func nursingStart() {
    step("nursing-start", flow: "nursing") {
      let stop = app.buttons["stopNursing"]
      if stop.exists { press(stop) }
      press(app.buttons["logNursing"])
      app.buttons["Left"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop button missing after start")
      XCTAssertEqual(element("runningFeed").label, "Nursing, left side")
    }
  }

  @MainActor
  private func nursing() {
    let feed = element("runningFeed")
    let stop = app.buttons["stopNursing"]
    nursingStart()
    step("nursing-switch", flow: "nursing") {
      press(app.buttons["switchSide"])
      let switched = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "label == %@", "Nursing, right side"), object: feed)
      XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 10), .completed, "Side did not switch")
    }
    step("nursing-relaunch", flow: "nursing") {
      launch(mode)
      XCTAssertTrue(stop.waitForExistence(timeout: 15), "Timer lost after relaunch")
      XCTAssertEqual(feed.label, "Nursing, right side")
      XCTAssertFalse((feed.value as? String ?? "").isEmpty, "Timer shows no elapsed time")
    }
    step("nursing-stop", flow: "nursing") {
      press(stop)
      assertSaved("Feed saved on this iPhone")
      XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10), "Start button missing after stop")
    }
    nursingWithoutSide()
  }

  @MainActor
  private func diapers() {
    for kind in ["Wet", "Dirty", "Mixed"] {
      step("diaper-\(kind.lowercased())", flow: "diaper") {
        press(app.buttons["logDiaper"])
        app.buttons[kind].tap()
        assertSaved("\(kind) diaper saved on this iPhone")
        let last = element("lastDiaper").label
        XCTAssertTrue(last.hasPrefix("Diaper, \(kind.lowercased())"), last)
      }
    }
  }

  @MainActor
  private func privacy() {
    step("privacy-cover", flow: "privacy", audit: false, restore: { self.returnToApp() }, {
      XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 10))
      coverApp(hiding: app.buttons["logBottle"])
      XCTAssertFalse(element("lastFeed").exists, "Last feed visible while inactive")
    })
  }

  @MainActor
  private func nightAuto() {
    step("night-auto", flow: "night-palette") {
      launch(.light, night: "automatic")
      let hour = Calendar.current.component(.hour, from: Date())
      XCTAssertTrue(app.buttons["logBottle"].waitForExistence(timeout: 15), "Quick log did not open")
      try assertPalette(hour >= 22 || hour < 6 ? .night : .light)
    }
  }

  @MainActor
  private func estimate() {
    step("estimate-off", flow: "estimate") {
      launch(.light, arguments: ["-nextFeedIntervalMinutes", "0"])
      let off = app.buttons["nextFeedEstimate"]
      XCTAssertTrue(off.waitForExistence(timeout: 10), "Off card missing")
      XCTAssertTrue(off.label.hasPrefix("Next feed estimate is off"))
    }
    step("estimate-on", flow: "estimate") {
      launch(.light, arguments: ["-nextFeedIntervalMinutes", "180"])
      let around = text(startingWith: "Next feed estimate: around")
      XCTAssertTrue(around.waitForExistence(timeout: 15), "Estimate missing with a 3 h interval")
    }
    launch(.light)
  }

  /// Last step of the light run: Siri on a CI simulator may not answer.
  @MainActor
  private func siri() {
    step("siri-diaper", flow: "siri") {
      // Timeline steps edit the newest diaper; ask for a kind that differs from it.
      let kind = element("lastDiaper").label.hasPrefix("Diaper, wet") ? "dirty" : "wet"
      XCUIDevice.shared.siriService.activate(voiceRecognitionText: "Log a \(kind) diaper in Changelog")
      sleep(8)
      app.activate()
      let target = NSPredicate(format: "label BEGINSWITH %@", "Diaper, \(kind)")
      let logged = XCTNSPredicateExpectation(predicate: target, object: element("lastDiaper"))
      XCTAssertEqual(
        XCTWaiter.wait(for: [logged], timeout: 15), .completed, "Siri did not log the \(kind) diaper")
    }
  }

  @MainActor
  private func planned() {
    // (flow, element id) for features planned but not shipped; each records `skipped` until it ships.
    let flows: [(String, String)] = []
    for (flow, id) in flows {
      step(flow, flow: flow) { try probe(id) }
    }
  }

  /// Partner the next morning: fix the newest mixed diaper, remove an entry, undo.
  @MainActor
  private func timeline() {
    let rows = app.descendants(matching: .any).matching(identifier: "timelineRow")
    let mixed = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", "mixed"))
    step("timeline-open", flow: "timeline") {
      app.tabBars.buttons["Timeline"].tap()
      XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "Timeline shows no entries")
    }
    step("timeline-edit", flow: "timeline", restore: { self.closeEditor() }, {
      let before = mixed.count
      press(mixed.firstMatch)
      XCTAssertTrue(app.navigationBars["Edit entry"].waitForExistence(timeout: 10), "Editor did not open")
      element("entryDiaperKind").tap()
      app.buttons["Dirty"].tap()
      app.buttons["entrySave"].tap()
      wait(for: mixed, count: before - 1, "Mixed diaper not changed to dirty")
    })
    step("timeline-delete", flow: "timeline", restore: { self.closeEditor() }, {
      let before = rows.count
      press(rows.firstMatch)
      XCTAssertTrue(app.buttons["entryDelete"].waitForExistence(timeout: 10), "Delete missing")
      app.buttons["entryDelete"].tap()
      app.buttons["Remove from timeline"].tap()
      wait(for: rows, count: before - 1, "Entry not removed")
      XCTAssertTrue(app.buttons["entryUndo"].waitForExistence(timeout: 10), "Undo missing after removal")
    })
    step("timeline-undo", flow: "timeline") {
      let before = rows.count
      app.buttons["entryUndo"].tap()
      wait(for: rows, count: before + 1, "Undo did not restore the entry")
    }
    app.tabBars.buttons["Today"].tap()
  }
}

extension QATourTests {
  @MainActor
  private func wait(for query: XCUIElementQuery, count: Int, _ message: String) {
    let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count), object: query)
    XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 10), .completed, message)
  }

  @MainActor
  func closeEditor() {
    let titles = ["Edit entry", "Add measurement", "Edit measurement", "Add note", "Edit note"]
    let cancel = app.buttons["Cancel"].firstMatch
    if titles.contains(where: { app.navigationBars[$0].exists }), cancel.isHittable, cancel.isEnabled {
      cancel.tap()
    }
  }

  @MainActor
  private func probe(_ id: String) throws {
    guard element(id).waitForExistence(timeout: 2) else {
      throw Skip(reason: "Not shipped: no element `\(id)`.")
    }
    throw Uncovered(reason: "Element `\(id)` exists; add QA tour steps for this flow.")
  }

  @MainActor
  private func openBottle() {
    press(app.buttons["logBottle"])
    XCTAssertTrue(saveButton.waitForExistence(timeout: 10), "Bottle sheet did not open")
  }

  /// The sheet shows a stepper; tapping its value opens the text field (prefilled from the last bottle).
  @MainActor
  private func typeAmount(_ text: String) {
    let clear = app.buttons["Clear amount"]
    if clear.exists { clear.tap() }
    if !amount.exists { element("amountValue").tap() }
    XCTAssertTrue(amount.waitForExistence(timeout: 5), "Amount field did not open")
    replace(amount, with: text)
  }

  @MainActor
  private func saveBottle() {
    let sheet = app.scrollViews.containing(.button, identifier: "saveBottle").firstMatch
    for _ in 0..<4 where !saveButton.isHittable { drag(sheet, from: 0.65, to: 0.25) }
    saveButton.tap()
    XCTAssertTrue(saveButton.waitForNonExistence(timeout: 10), "Bottle sheet stayed open")
  }

  @MainActor
  private func cancelSheet() {
    if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() }
    XCTAssertTrue(saveButton.waitForNonExistence(timeout: 10), "Sheet stayed open")
  }

  @MainActor
  private func returnToSheet() {
    returnToApp()
    XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet lost after returning")
    XCTAssertEqual(amount.value as? String, "75", "Typed amount lost after returning")
    cancelSheet()
  }

  @MainActor
  func stopPumping() {
    cancelSheet()
    let stop = app.buttons["stopPumping"]
    if stop.exists { press(stop) }
    let skip = app.buttons["skipPumpAmount"]
    if skip.waitForExistence(timeout: 5) { skip.tap() }
  }
}

extension QATourTests {
  /// Bottle extras, light run: ounces, milk type remembered for the next bottle.
  @MainActor
  private func bottleOptions() {
    step("bottle-ounces", flow: "bottle", restore: { self.cancelSheet() }, {
      openBottle()
      app.buttons["Fluid ounces"].tap()
      typeAmount("4")
      saveBottle()
      assertSaved("Bottle saved on this iPhone")
      let label = element("lastFeed").label
      XCTAssertTrue(label.contains("Bottle, 4 "), label)
    })
    step("milk-type", flow: "bottle", restore: { self.cancelSheet() }, {
      openBottle()
      app.buttons["Milliliters"].tap()
      app.buttons["Breast milk"].tap()
      XCTAssertTrue(app.buttons["Breast milk"].isSelected, "Breast milk not selected")
      app.buttons["amountChip90"].tap()
      saveBottle()
      assertSaved("Bottle saved on this iPhone")
      let label = element("lastFeed").label
      XCTAssertTrue(label.lowercased().contains("breast milk"), label)
      openBottle()
      XCTAssertTrue(app.buttons["Breast milk"].isSelected, "Milk type not remembered")
      cancelSheet()
    })
  }

  /// Pumping: past entry, timer across relaunch, stop and skip the amount.
  @MainActor
  private func pumping() {
    let running = element("runningPump")
    step("pump-past", flow: "pumping", restore: { self.cancelSheet() }, {
      press(app.buttons["logPump"])
      app.buttons["Log a past pump"].tap()
      XCTAssertTrue(app.buttons["savePump"].waitForExistence(timeout: 10), "Past pump sheet did not open")
      app.buttons["amountChip90"].tap()
      app.buttons["savePump"].tap()
      assertSaved("Pump saved on this iPhone")
    })
    step("pump-start", flow: "pumping", restore: { self.stopPumping() }, {
      press(app.buttons["logPump"])
      app.buttons["Start pumping"].tap()
      XCTAssertTrue(running.waitForExistence(timeout: 10), "Pump timer missing after start")
    })
    step("pump-relaunch", flow: "pumping", restore: { self.stopPumping() }, {
      launch(mode)
      XCTAssertTrue(running.waitForExistence(timeout: 15), "Pump timer lost after relaunch")
    })
    step("pump-stop", flow: "pumping", restore: { self.stopPumping() }, {
      press(app.buttons["stopPumping"])
      let skip = app.buttons["skipPumpAmount"]
      XCTAssertTrue(skip.waitForExistence(timeout: 10), "Pump amount sheet missing after stop")
      skip.tap()
      XCTAssertTrue(app.buttons["logPump"].waitForExistence(timeout: 10), "Pump did not stop")
      XCTAssertFalse(running.exists, "Pump timer still shown")
    })
  }
}
