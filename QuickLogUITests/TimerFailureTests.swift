import XCTest

#if DEBUG && targetEnvironment(simulator)
  final class TimerFailureTests: EvidenceTestCase {
    @MainActor
    func testTimerControlsPreserveFailedDiaperUntilRetry() {
      continueAfterFailure = false
      let app = XCUIApplication()
      app.launchArguments = [
        "-syntheticJournal", "-syntheticSaveFailure", "diaper", "-syntheticKeepSavedBanner",
      ]
      app.launch()

      let stopNursing = app.buttons["stopNursing"]
      let start = app.buttons["logNursing"]
      XCTAssertTrue(start.waitForExistence(timeout: 10))
      startNursing("Left", in: app)
      XCTAssertTrue(stopNursing.waitForExistence(timeout: Self.busyTimeout))
      logDiaper("Wet", in: app)

      let retry = app.buttons["Retry saving the diaper"]
      let discard = app.buttons["Discard the diaper"]
      let scroll = app.scrollViews.firstMatch
      reveal(retry, in: scroll, towardTop: false)
      assertActionable(discard)
      let switchSide = app.buttons["switchSide"]
      reveal(switchSide, in: scroll, towardTop: true)
      assertActionable(stopNursing)
      switchSide.tap()
      XCTAssertTrue(switchSide.wait(for: \.label, toEqual: "Switch to left", timeout: 10))
      stopNursing.tap()
      XCTAssertTrue(stopNursing.waitForNonExistence(timeout: 10))
      XCTAssertTrue(start.exists)
      XCTAssertTrue(
        app.staticTexts["savedBanner"].wait(
          for: \.label, toEqual: "Feed saved", timeout: 10))
      reveal(retry, in: scroll, towardTop: false)
      assertActionable(discard)
      retry.tap()
      XCTAssertTrue(retry.waitForNonExistence(timeout: 10))
      XCTAssertFalse(discard.exists)
      XCTAssertTrue(
        app.staticTexts["savedBanner"].wait(
          for: \.label, toEqual: "Wet diaper saved", timeout: 10))
    }

    @MainActor
    private func reveal(_ button: XCUIElement, in scroll: XCUIElement, towardTop: Bool) {
      for _ in 0..<8 where !button.isHittable {
        let above = button.exists ? button.frame.midY < scroll.frame.midY : towardTop
        let from = scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: above ? 0.2 : 0.5))
        let end = scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: above ? 0.5 : 0.2))
        from.press(
          forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
      }
      assertActionable(button)
    }

    private func assertActionable(
      _ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
      XCTAssertTrue(button.waitForExistence(timeout: 10), file: file, line: line)
      XCTAssertTrue(button.isEnabled, file: file, line: line)
      XCTAssertTrue(button.isHittable, file: file, line: line)
    }
  }
#endif
