import XCTest

extension QATourTests {
  @MainActor
  func discardFailures(at mode: Mode) {
    launch(mode, arguments: ["-syntheticJournal", "-syntheticSaveFailure", "diaper"])
    let warning = text(startingWith: "Couldn't save the diaper")
    let retry = app.buttons["Retry saving the diaper"]
    let discard = app.buttons["Discard the diaper"]
    let alreadySaved = app.staticTexts["Already saved. You can remove this entry in Timeline."]

    step("diaper-save-failed", flow: "diaper") {
      logWetDiaper()
      XCTAssertTrue(warning.waitForExistence(timeout: 10), "Missing failed-entry banner")
      XCTAssertTrue(warning.label.contains("Wet diaper"), warning.label)
      XCTAssertTrue(warning.label.contains("Your entry is kept on this screen."), warning.label)
      XCTAssertTrue(retry.exists && retry.isEnabled)
      XCTAssertTrue(discard.exists && discard.isEnabled)
      if mode == .ax5 {
        XCTAssertTrue(warning.isHittable && retry.isHittable && discard.isHittable)
        XCTAssertLessThan(discard.frame.maxY, app.tabBars.firstMatch.frame.minY)
      } else {
        frameBanner(warning, through: discard)
      }
    }
    step("diaper-discard-absent", flow: "diaper") {
      press(discard)
      XCTAssertTrue(warning.waitForNonExistence(timeout: 10), "Discard did not clear the failure")
      XCTAssertTrue(app.buttons["logDiaper"].isEnabled)
      XCTAssertFalse(app.alerts.firstMatch.exists)
      XCTAssertFalse(app.sheets.firstMatch.exists)
      XCTAssertFalse(discard.exists)
      XCTAssertFalse(retry.exists)
      XCTAssertFalse(alreadySaved.exists)
      XCTAssertFalse(element("lastDiaper").exists, "Discard created a diaper")
    }

    launch(mode, arguments: ["-syntheticJournal", "-syntheticUnconfirmedWrite", "diaper"])
    step("diaper-discard-landed", flow: "diaper") {
      logWetDiaper()
      XCTAssertTrue(discard.waitForExistence(timeout: 10), "Missing Discard for unconfirmed write")
      press(discard)
      XCTAssertTrue(alreadySaved.waitForExistence(timeout: 10), "Missing Already saved banner")
      XCTAssertFalse(warning.exists)
      XCTAssertTrue(element("lastDiaper").label.hasPrefix("Diaper, wet"), "Landed diaper lost")
      frameBanner(alreadySaved, through: alreadySaved)
    }
  }

  @MainActor
  private func logWetDiaper() {
    press(app.buttons["logDiaper"])
    app.buttons["Wet"].tap()
  }

  /// Frame the banner before `step` takes its screenshot.
  @MainActor
  private func frameBanner(_ title: XCUIElement, through last: XCUIElement) {
    guard title.exists && last.exists else { return XCTFail("Banner content missing") }
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<12 {
      let top = max(scroll.frame.minY, app.navigationBars.firstMatch.frame.maxY)
      let bottom =
        mode == .ax5 ? app.tabBars.firstMatch.frame.minY : app.buttons["logDiaper"].frame.minY
      let start = title.frame.minY
      let end = min(last.frame.maxY, start + bottom - top)
      if start >= top - 4 && end <= bottom + 4 && title.isHittable { return }
      let offset = (start + end - top - bottom) / (2 * scroll.frame.height)
      drag(scroll, from: 0.5, to: 0.5 - min(0.3, max(-0.3, offset)))
    }
    XCTAssertTrue(title.isHittable, "Banner not visible for screenshot")
  }
}
