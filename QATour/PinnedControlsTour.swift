import XCTest

/// AX5: running-timer and pump controls stay above the tab bar (#263).
extension QATourTests {
  @MainActor
  func pinnedControls() {
    step("pinned-timer-controls", flow: "nursing") {
      assertPinned("switchSide", "stopNursing")
      assertTrayInset()
      app.tabBars.buttons["Timeline"].tap()
      XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
      assertPinned("stopNursing")
      assertTrayInset()
      app.tabBars.buttons["Today"].tap()
      app.buttons["switchSide"].tap()
      let switched = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "label == %@", "Nursing, right side"),
        object: element("runningFeed"))
      XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 10), .completed)
    }
    step(
      "pinned-pump-stop", flow: "pumping", restore: { self.stopPumping() },
      {
        press(app.buttons["logPump"])
        app.buttons["Start pumping"].tap()
        XCTAssertTrue(app.buttons["stopPumping"].waitForExistence(timeout: 10))
        assertPinned("switchSide", "stopNursing", "stopPumping")
        try assertSwitchLabelReads(app.buttons["switchSide"], expected: "Switch to left")
        app.buttons["stopPumping"].tap()
        let skip = app.buttons["skipPumpAmount"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10))
        skip.tap()
      })
    step("nursing-stop", flow: "nursing") {
      assertPinned("stopNursing")
      app.buttons["stopNursing"].tap()
      assertSaved("Feed saved on this iPhone")
    }
  }

  @MainActor
  private func assertPinned(_ ids: String...) {
    let tabBar = app.tabBars.firstMatch
    for id in ids {
      let control = app.buttons[id]
      XCTAssertTrue(control.isHittable, id)
      XCTAssertGreaterThanOrEqual(control.frame.width, 44, id)
      XCTAssertGreaterThanOrEqual(control.frame.height, 44, id)
      XCTAssertLessThanOrEqual(control.frame.maxY, tabBar.frame.minY, id)
    }
  }

  @MainActor
  private func assertTrayInset() {
    let tray = element("pinnedTray")
    XCTAssertTrue(tray.waitForExistence(timeout: 10))
    XCTAssertGreaterThan(tray.frame.minX, app.frame.minX)
    XCTAssertLessThan(tray.frame.maxX, app.frame.maxX)
    XCTAssertLessThanOrEqual(tray.frame.maxY, app.tabBars.firstMatch.frame.minY)
  }
}
