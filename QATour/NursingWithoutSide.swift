import XCTest

extension QATourTests {
  @MainActor
  func nursingWithoutSide() {
    let feed = element("runningFeed")
    let stop = app.buttons["stopNursing"]
    let setSide = app.buttons["setSide"]
    step("nursing-no-side", flow: "nursing") {
      press(app.buttons["logNursing"])
      app.buttons["No side"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop button missing after start")
      XCTAssertEqual(feed.label, "Nursing")
      XCTAssertEqual(setSide.label, "Set side")
      XCTAssertFalse(app.buttons["switchSide"].exists)
    }
    step("nursing-side-menu", flow: "nursing", audit: false) {
      press(setSide)
      XCTAssertTrue(app.buttons["Left"].exists)
      XCTAssertTrue(app.buttons["Right"].exists)
    }
    step("nursing-set-side", flow: "nursing", restore: { self.stopNursing() }, {
      let side = mode == .night ? "Right" : "Left"
      app.buttons[side].tap()
      let switchSide = app.buttons["switchSide"]
      XCTAssertTrue(switchSide.waitForExistence(timeout: 10))
      XCTAssertEqual(feed.label, "Nursing, \(side.lowercased()) side")
      XCTAssertEqual(switchSide.label, mode == .night ? "Switch to left" : "Switch to right")
    })
    step("nursing-last-feed-short", flow: "nursing") {
      press(app.buttons["logNursing"])
      app.buttons["Left"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10))
      stopNursing()
      assertSaved("Feed saved on this iPhone")
      let lastFeed = element("lastFeed")
      XCTAssertTrue(lastFeed.waitForExistence(timeout: 10))
      let label = lastFeed.label
      XCTAssertNotNil(
        label.range(of: #"^Last feed.*Ended (just now|\d+ min ago).*under 1 min"#, options: .regularExpression),
        label)
    }
  }

  @MainActor
  private func stopNursing() {
    let stop = app.buttons["stopNursing"]
    if stop.exists { press(stop) }
    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10), "Nursing did not stop")
  }
}
