import XCTest

#if DEBUG && targetEnvironment(simulator)
  final class TimerFailureTests: XCTestCase {
    @MainActor
    func testTimerControlsPreserveFailedDiaperUntilRetry() {
      continueAfterFailure = false
      let app = XCUIApplication()
      app.launchArguments = [
        "-syntheticJournal", "-syntheticSaveFailure", "diaper", "-syntheticKeepSavedBanner",
      ]
      app.launch()

      let stopNursing = app.buttons["stopNursing"]
      let stopPumping = app.buttons["stopPumping"]
      let start = app.buttons["logNursing"]
      XCTAssertTrue(start.waitForExistence(timeout: 10))
      start.tap()
      // Menus and sheets appear late while a fresh simulator still migrates data (merge group 49806153859:
      // `Failed to tap "Left" Button: No matches found`, 150 s; the PR run passed in 55 s).
      tap(app.buttons["Left"], until: stopNursing)
      app.buttons["logPump"].tap()
      tap(app.buttons["Start pumping"], until: stopPumping)
      app.buttons["logDiaper"].tap()
      tapWhenShown(app.buttons["Wet"])

      let retry = app.buttons["Retry saving the diaper"]
      let discard = app.buttons["Discard the diaper"]
      let scroll = app.scrollViews.firstMatch
      reveal(retry, in: scroll, towardTop: false)
      assertActionable(discard)
      let switchSide = app.buttons["switchSide"]
      reveal(switchSide, in: scroll, towardTop: true)
      assertActionable(stopNursing)
      assertActionable(stopPumping)
      switchSide.tap()
      XCTAssertTrue(switchSide.wait(for: \.label, toEqual: "Switch to left", timeout: 10))
      stopNursing.tap()
      XCTAssertTrue(stopNursing.waitForNonExistence(timeout: 10))
      XCTAssertTrue(start.exists)
      XCTAssertTrue(
        app.staticTexts["savedBanner"].wait(
          for: \.label, toEqual: "Feed saved on this iPhone", timeout: 10))
      reveal(retry, in: scroll, towardTop: false)
      assertActionable(discard)
      assertActionable(stopPumping)

      stopPumping.tap()
      let skip = app.buttons["skipPumpAmount"]
      XCTAssertTrue(skip.waitForExistence(timeout: 10))
      skip.tap()
      XCTAssertTrue(stopPumping.waitForNonExistence(timeout: 10))
      reveal(retry, in: scroll, towardTop: false)
      assertActionable(discard)
      retry.tap()
      XCTAssertTrue(retry.waitForNonExistence(timeout: 10))
      XCTAssertFalse(discard.exists)
      XCTAssertTrue(
        app.staticTexts["savedBanner"].wait(
          for: \.label, toEqual: "Wet diaper saved on this iPhone", timeout: 10))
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

    @MainActor
    private func tapWhenShown(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertTrue(button.waitForExistence(timeout: 10), file: file, line: line)
      button.tap()
    }

    /// Merge group 49901748482: `Left` was tapped after a scroll-to-visible on a migrating
    /// simulator, and `stopNursing` was still missing 10 s later. Tap again only while the
    /// button is still shown.
    @MainActor
    private func tap(
      _ button: XCUIElement, until target: XCUIElement, file: StaticString = #filePath,
      line: UInt = #line
    ) {
      XCTAssertTrue(button.waitForExistence(timeout: 10), file: file, line: line)
      for _ in 0..<3 {
        // Merge group 50248674490: reading `isHittable` while the button still laid out failed the test
        // ("Activation point invalid"); the wait polls instead.
        if button.wait(for: \.isHittable, toEqual: true, timeout: 5) { button.tap() }
        if target.waitForExistence(timeout: 20) { return }
      }
      XCTFail("\(target) never appeared", file: file, line: line)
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
