import XCTest

final class WidgetScreenshotTests: EvidenceTestCase {
  @MainActor
  func testWidgetBoards() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    captureFixedFaces(in: app)
    capturePrivacyFaces(in: app)
    try captureQuickLogFaces(in: app)
  }

  /// The installed widget: iOS's own editor sets the button order, so no board can show it. Runs last and once: a
  /// retry finds the widget already placed.
  @MainActor
  func testQuickLogEditor() throws {
    let app = try launchOnFreshSimulator(.light)
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    tapWhenEnabled(app.tabBars.buttons["Timeline"])
    let empty = app.staticTexts["No entries yet."]
    XCTAssertTrue(empty.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.tabBars.buttons["Today"])
    XCUIDevice.shared.press(.home)

    let rows = app.buttons.matching(identifier: "timelineRow")
    var newest = ""
    try captureInstalledQuickLog(on: springboard) { small in
      let page = try homeWidgetPage(on: springboard)
      let bottle = small.buttons["Log bottle"]
      tapWhenEnabled(bottle)
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: Self.busyTimeout))
      let save = app.buttons["saveBottle"]
      XCTAssertTrue(save.waitForExistence(timeout: Self.busyTimeout))
      tapWhenEnabled(app.buttons["Cancel"])
      XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout))
      tapWhenEnabled(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(empty.waitForExistence(timeout: Self.busyTimeout))
      tapWhenEnabled(app.tabBars.buttons["Today"])
      XCUIDevice.shared.press(.home)
      try showHomeWidgetPage(page, on: springboard)
      XCTAssertTrue(bottle.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertFalse((bottle.value as? String ?? "").contains("Logged"))

      app.activate()
      seedJournal(app)
      tapWhenEnabled(app.buttons["stopNursing"])
      assertSaved("Feed saved", in: app)
      tapWhenEnabled(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Self.busyTimeout))
      newest = rows.firstMatch.label
      XCTAssertFalse(newest.hasPrefix("Bottle"), newest)
      XCUIDevice.shared.press(.home)
      try showHomeWidgetPage(page, on: springboard)
    }
    // The widget's one tap saved one bottle: not lost, not doubled.
    app.activate()
    let saved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label BEGINSWITH %@", "Bottle, 120"), object: rows.firstMatch)
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: Self.busyTimeout), .completed)
    XCTAssertEqual(rows.element(boundBy: 1).label, newest)
  }

  /// In-app Lock Screen faces. Reports every mismatch at once (#509 met one per red round).
  @MainActor
  func testLockWidgetFaces() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    try captureCareTimeHeads(in: app)
    var mismatches: [String] = []
    for (composition, mode) in [
      ("gallery", "light"), ("gallery", "dark"),
      ("rows", "light"), ("rows", "dark"),
      ("placed", "light"), ("placed", "dark"), ("placed", "ax5"),
    ] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + lockWidgetArguments(mode: mode, composition: composition)
      if mode == "ax5" {
        app.launchArguments += [
          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
      }
      app.launch()
      let frame = element("widget-lock-\(composition)", in: app)
      XCTAssertTrue(frame.waitForExistence(timeout: Self.busyTimeout))
      for (state, label) in lockLabels(composition) {
        let face = element(LockEstimateFixture.faceID(state), in: app)
        let spoken = LockEstimateFixture.spokenLabels(in: face)
        if spoken != [label] {
          mismatches.append("\(composition)-\(mode)-\(state): \(spoken)")
        }
      }
      let attachment = XCTAttachment(screenshot: frame.screenshot())
      attachment.name = "widget-face-lock-\(composition)-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertEqual(mismatches, [], "Each Lock Screen face must speak only its summary.")
    assertLargeTotalsAtCap(in: app)
    captureSmallHeroesAtCap(in: app)
    captureLargeAfterMidnight(in: app)
  }

  @MainActor
  private func lockLabels(_ composition: String) -> [(String, String)] {
    let idle = LockEstimateFixture.ahead.spokenLabel
    if composition == "placed" { return [("placed-estimate", idle)] }
    if composition == "rows" { return LockEstimateFixture.rowsLabels }
    let prefix = "Next feed estimate. "
    return [
      ("gallery-estimate", idle),
      ("gallery-detail", idle),
      ("ahead", prefix + "Last feed 1 hour 48 minutes ago. Estimated feed at 12:58 PM."),
      ("past", prefix + "Last feed 3 hours 15 minutes ago. Estimated feed at 5:10 PM."),
      ("running", LockEstimateFixture.running.spokenLabel),
      ("none", LockEstimateFixture.none.spokenLabel),
      ("first-use", LockEstimateFixture.firstUse.spokenLabel),
      ("old", LockEstimateFixture.old.spokenLabel),
      ("practice", LockEstimateFixture.practice.spokenLabel),
      ("unavailable", LockEstimateFixture.unavailable.spokenLabel),
    ]
  }
}

extension WidgetScreenshotTests {
  @MainActor
  private func capturePrivacyFaces(in app: XCUIApplication) {
    for mode in ["light", "dark"] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + widgetFaceArguments("idle", mode: mode) + ["-qaWidgetPrivacy", "YES"]
      app.launch()
      for state in ["idle", "running", "practice"] {
        let face = element("widget-lock-\(state)", in: app)
        XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
        let feed =
          state == "running" ? "Feed in progress, 12 minutes" : "Last feed, 2 hours 5 minutes ago"
        let times = "\(feed). Last diaper, 45 minutes ago."
        let feeds = state == "running" ? 6 : 5
        let history = "Last 12 hours: \(feeds) feeds and 5 diapers."
        let expected = state == "practice" ? "Practice. \(times)" : "\(times) \(history)"
        XCTAssertEqual(face.label, expected)
        let attachment = XCTAttachment(screenshot: face.screenshot())
        attachment.name = "widget-face-lock-\(state)-\(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      if mode == "light" {
        let small = element("widget-small", in: app)
        XCTAssertTrue(small.waitForExistence(timeout: Self.busyTimeout))
        let attachment = XCTAttachment(screenshot: small.screenshot())
        attachment.name = "widget-face-small-redacted-light"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      let redactedCases = [
        (widgetFaceArguments("running", mode: mode), "face", [HomeSize.large]),
        (quickLogFaceArguments(.both, mode: mode), "quick-log", [.small, .medium]),
      ]
      for (arguments, source, sizes) in redactedCases {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + arguments + ["-qaWidgetHomePrivacy", "YES"]
        app.launch()
        for size in sizes {
          let face = element("widget-\(size.rawValue)", in: app)
          XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
          let attachment = XCTAttachment(screenshot: face.screenshot())
          attachment.name = "widget-\(source)-\(size.rawValue)-redacted-\(mode)"
          attachment.lifetime = .keepAlways
          add(attachment)
        }
      }
    }
  }

  @MainActor
  private func captureFixedFaces(in app: XCUIApplication) {
    for state in ["idle", "running", "dense"] {
      for mode in ["light", "dark"] {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + widgetFaceArguments(state, mode: mode)
        app.launch()
        let running = state == "running"
        let sizes: [HomeSize] =
          state == "dense" ? [mode == "light" ? .medium : .large] : HomeSize.allCases
        for size in sizes {
          let face = element("widget-\(size.rawValue)", in: app)
          XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
          let labels = face.descendants(matching: .any).allElementsBoundByIndex.map(\.label)
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
          for text in [
            running ? "Nursing, left side" : "Last feed, bottle, 120 milliliters",
            running ? "12 minutes elapsed" : "2 hours 5 minutes ago",
            "Last diaper, wet, 45 minutes ago", "Last 12 hours",
          ] {
            XCTAssertTrue(labels.contains(text), "\(text) missing: \(labels)")
          }
          if size != .small {
            XCTAssertTrue(labels.contains(running ? "2:29 PM" : "around 3:36 PM"), labels)
          }
          let summaries = face.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Last 12 hours"))
          XCTAssertEqual(
            summaries.count, 1,
            summaries.allElementsBoundByIndex.map(\.debugDescription).joined(separator: "\n"))
          let line = summaries.firstMatch
          XCTAssertEqual(line.identifier, "widgetDayLine")
          if state == "dense" {
            XCTAssertTrue((line.value as? String)?.contains("8 feeds and 6 diapers") == true)
          }
          let attachment = XCTAttachment(screenshot: face.screenshot())
          attachment.name = "widget-face-\(size.rawValue)-\(state)-\(mode)"
          attachment.lifetime = .keepAlways
          add(attachment)
        }
      }
    }
  }
}
