import XCTest

extension QATourTests {
  @MainActor
  func nursingWithoutSide() {
    let feed = element("runningFeed")
    let stop = app.buttons["stopNursing"]
    let setSide = app.buttons["switchSide"]
    step("nursing-no-side", flow: "nursing") {
      press(app.buttons["logNursing"])
      app.buttons["No side"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop button missing after start")
      XCTAssertEqual(feed.label, "Nursing")
      XCTAssertEqual(setSide.label, "Set side")
    }
    step("nursing-side-menu", flow: "nursing", audit: false) {
      press(setSide)
      XCTAssertTrue(app.buttons["Left"].exists)
      XCTAssertTrue(app.buttons["Right"].exists)
    }
    step("nursing-set-side", flow: "nursing", restore: { self.stopNursing() }, {
      let side = mode == .night ? "Right" : "Left"
      app.buttons[side].tap()
      expectSidePill(mode == .night ? "Switch to left" : "Switch to right")
      XCTAssertEqual(feed.label, "Nursing, \(side.lowercased()) side")
    })
    step("nursing-last-feed-short", flow: "nursing") {
      press(app.buttons["logNursing"])
      app.buttons["Left"].tap()
      XCTAssertTrue(stop.waitForExistence(timeout: 10))
      stopNursing()
      assertSaved("Feed saved")
      let lastFeed = element("lastFeed")
      XCTAssertTrue(lastFeed.waitForExistence(timeout: 10))
      let label = lastFeed.label
      XCTAssertNotNil(
        label.range(
          of: #"^Last feed.*Ended (just now|\d+ minutes? ago).*under 1 minute"#,
          options: .regularExpression),
        label)
    }
  }

  @MainActor
  func nursingLastFeedOrder() {
    launch(.light, arguments: ["-syntheticJournal", "-syntheticThreeMinuteFeed"])
    let picker = app.buttons["switchSide"]
    step("timeline-set-side", flow: "nursing") {
      press(app.buttons["logNursing"])
      app.buttons["No side"].tap()
      XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: 10))
      app.tabBars.buttons["Timeline"].tap()
      expectSidePill("Set side")
      press(picker)
      XCTAssertTrue(app.buttons["Right"].exists)
      app.buttons["Left"].tap()
      expectSidePill("Switch to right")
    }
    step("nursing-last-feed-order", flow: "nursing") {
      app.tabBars.buttons["Today"].tap()
      expectSidePill("Switch to right")
      press(picker)
      expectSidePill("Switch to left")
      stopNursing()
      assertSaved("Feed saved")
      let lastFeed = element("lastFeed")
      XCTAssertTrue(lastFeed.waitForExistence(timeout: 10))
      let label = lastFeed.label
      XCTAssertNotNil(
        label.range(
          of: #"^Last feed.*Ended (just now|\d+ minutes? ago), 3 minutes, nursing, right side"#,
                    options: .regularExpression), label)
    }
  }

  @MainActor
  private func expectSidePill(_ label: String) {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", label), object: app.buttons["switchSide"])
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
  }

  @MainActor
  private func stopNursing() {
    let stop = app.buttons["stopNursing"]
    if stop.exists { press(stop) }
    XCTAssertTrue(app.buttons["logNursing"].waitForExistence(timeout: 10), "Nursing did not stop")
  }
}
