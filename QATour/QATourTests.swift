import XCTest

/// QA tour: every shipped flow on a fresh simulator with synthetic entries, as a tired
/// one-handed parent would use it. `scripts/qa-tour.sh` runs it once per mode: light, dark and
/// night run every flow; AX5 runs the main screens. Planned flows probe for their element and
/// record `skipped` until it ships, then `uncovered` until the feature PR adds steps here (AGENTS.md).
final class QATourTests: TourCase {
  @MainActor
  func testTour() throws {
    let mode = try startTour()
    launch(mode)
    if mode == .ax5 {
      home()
      nursingStart()
      step("nursing-stop", flow: "nursing") {
        press(app.buttons["stopNursing"])
        assertSaved("Feed saved on this iPhone")
      }
      bottleSheet()
      return finishTour()
    }
    home()
    bottle()
    nursing()
    diapers()
    privacy()
    timeline()
    if mode == .light {
      ounces()
      nightAuto()
      estimate()
      planned()
      siri()
    }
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
  private func bottleSheet() {
    step("bottle-sheet", flow: "bottle") {
      press(app.buttons["logBottle"])
      XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet did not open")
      chooseUnit(["Milliliters", "mL"])
      replace(amount, with: "120")
      XCTAssertEqual(amount.value as? String, "120")
    }
  }

  @MainActor
  private func bottle() {
    bottleSheet()
    step("bottle-save", flow: "bottle") {
      saveBottle()
      assertSaved("Bottle saved on this iPhone")
      XCTAssertTrue(element("lastBottle").label.hasPrefix("Bottle, 120 mL"), element("lastBottle").label)
    }
    step("bottle-invalid", flow: "bottle", restore: { self.cancelSheet() }, {
      press(app.buttons["logBottle"])
      XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet did not open")
      replace(amount, with: "0")
      let hint = app.staticTexts["Enter an amount greater than zero, or leave it blank."]
      XCTAssertTrue(hint.waitForExistence(timeout: 5), "Invalid amount hint missing")
      XCTAssertFalse(app.buttons["saveBottle"].isEnabled, "Save enabled for zero amount")
    })
    step("bottle-cover", flow: "privacy", audit: false, restore: { self.returnToSheet() }, {
      press(app.buttons["logBottle"])
      XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet did not open")
      replace(amount, with: "75")
      coverApp(hiding: amount)
      XCTAssertFalse(app.navigationBars["Bottle"].exists, "Bottle title visible while inactive")
    })
  }

  @MainActor
  private func ounces() {
    step("bottle-ounces", flow: "bottle") {
      press(app.buttons["logBottle"])
      XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet did not open")
      chooseUnit(["Fluid ounces", "fl oz"])
      replace(amount, with: "4")
      saveBottle()
      assertSaved("Bottle saved on this iPhone")
      XCTAssertTrue(element("lastBottle").label.hasPrefix("Bottle, 4 fl oz"), element("lastBottle").label)
    }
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
    step("nursing-no-side", flow: "nursing", restore: { self.stopNursing() }, {
      press(app.buttons["logNursing"])
      app.buttons["No side"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop button missing after start")
      XCTAssertEqual(feed.label, "Nursing")
    })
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
      XCTAssertFalse(element("lastBottle").exists, "Records visible while inactive")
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
      XCTAssertTrue(text(startingWith: "Next feed estimate is off").waitForExistence(timeout: 10), "Off card missing")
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
    let flows = [("pumping", "logPumping")]
    for (flow, id) in flows {
      step(flow, flow: flow) { try probe(id) }
    }
    step("milk-type", flow: "bottle", restore: { self.cancelSheet() }, {
      press(app.buttons["logBottle"])
      XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet did not open")
      try probe("milkType")
    })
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
  private func closeEditor() {
    if app.navigationBars["Edit entry"].exists { app.buttons["Cancel"].firstMatch.tap() }
  }

  @MainActor
  private func probe(_ id: String) throws {
    guard element(id).waitForExistence(timeout: 2) else {
      throw Skip(reason: "Not shipped: no element `\(id)`.")
    }
    throw Uncovered(reason: "Element `\(id)` exists; add QA tour steps for this flow.")
  }

  @MainActor
  private func chooseUnit(_ labels: [String]) {
    element("bottleUnit").tap()
    for label in labels where app.buttons[label].waitForExistence(timeout: 3) {
      return app.buttons[label].tap()
    }
    XCTFail("Unit menu item missing: \(labels)")
  }

  @MainActor
  private func saveBottle() {
    let save = app.buttons["saveBottle"]
    let sheet = app.scrollViews.containing(.textField, identifier: "bottleAmount").firstMatch
    for _ in 0..<4 where !save.isHittable { drag(sheet, from: 0.65, to: 0.25) }
    save.tap()
    XCTAssertTrue(amount.waitForNonExistence(timeout: 10), "Bottle sheet stayed open")
  }

  @MainActor
  private func cancelSheet() {
    if amount.exists { app.buttons["Cancel"].tap() }
    XCTAssertTrue(amount.waitForNonExistence(timeout: 10), "Bottle sheet stayed open")
  }

  @MainActor
  private func returnToSheet() {
    returnToApp()
    XCTAssertTrue(amount.waitForExistence(timeout: 10), "Bottle sheet lost after returning")
    XCTAssertEqual(amount.value as? String, "75", "Typed amount lost after returning")
    cancelSheet()
  }

  @MainActor
  private func stopNursing() {
    let stop = app.buttons["stopNursing"]
    if stop.exists { press(stop) }
    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10), "Nursing did not stop")
  }
}
