import XCTest

final class WidgetScreenshotTests: EvidenceTestCase {
  @MainActor
  func testSyntheticWidgets() throws {
    let app = try launchOnFreshSimulator(
      .light, arguments: ["-bottleVolumeUnit", "milliliters"],
      gate: "FRESH_WIDGET_SIMULATOR")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    enableStoredEstimate(in: app)
    XCUIDevice.shared.press(.home)
    assertNoWidget(on: springboard)

    app.activate()
    let seedStart = Date()
    seedJournal(app)
    // The seed's last row shows before its save confirms and re-enables Today's controls.
    tapWhenEnabled(app.buttons["stopNursing"])
    assertSaved("Feed saved", in: app)
    app.buttons["logBottle"].tap()
    app.buttons["amountChip120"].tap()
    app.buttons["saveBottle"].tap()
    assertSaved("Bottle saved", in: app)
    let around = try expectedEstimate(in: app)
    XCUIDevice.shared.press(.home)
    try captureInstalledQuickLog(on: springboard)

    // WidgetKit may coalesce rapid saves. Capture every family before changing the journal.
    for size in HomeSize.allCases.reversed() {
      try addHomeWidget(size, on: springboard)
      try capture(size, around: around, on: springboard, since: seedStart)
      if size != .small { try removeWidget(showing: "Last feed", on: springboard) }
    }

    let widgetPage = try captureSavedPracticeWidget(
      in: app, on: springboard, choose: choose, assertSaved: assertSaved)
    choose(app.buttons["Left"], from: app.buttons["logNursing"])
    assertSaved("Feed saved", in: app)
    for size in HomeSize.allCases {
      if size != .small {
        XCUIDevice.shared.press(.home)
        try removeWidget(showing: "Nursing, left", on: springboard)
        try addHomeWidget(size, on: springboard)
        // Foreground refresh republishes the running feed to the newly installed family.
        app.activate()
      }
      app.tabBars.buttons["Timeline"].tap()
      XCTAssertTrue(app.navigationBars["Timeline"].waitForExistence(timeout: 10))
      XCUIDevice.shared.press(.home)
      if size == .small { try showHomeWidgetPage(widgetPage, on: springboard) }
      try capture(size, around: nil, on: springboard, since: seedStart)
      section("Nursing, left", on: springboard).tap()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
      XCTAssertTrue(
        app.tabBars.buttons["Today"].wait(for: \.isSelected, toEqual: true, timeout: 10),
        "Widget tap must leave Timeline")
    }
    try assertPracticeWidget(in: app, on: springboard)
    captureFixedFaces(in: app)
    capturePrivacyFaces(in: app)
    captureQuickLogFaces(in: app)
  }

  /// In-app Lock Screen faces, first on the screens shard (scripts/ci-ios.sh). #509 reached this
  /// check only after SpringBoard placement, 53-61 min into each red round, one mismatch per round.
  /// Report every face at once.
  @MainActor
  func testLockWidgetFaces() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["WIDGET_FACES"] == "1", "Run by ci-ios.sh screens.")
    continueAfterFailure = false
    let app = XCUIApplication()
    var mismatches: [String] = []
    for (composition, mode) in [
      ("gallery", "light"), ("gallery", "dark"),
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
  }

  /// #626 review: Large keeps its totals strip at the widget Dynamic Type cap (xxLarge).
  @MainActor
  private func assertLargeTotalsAtCap(in app: XCUIApplication) {
    for state in ["idle", "running"] {
      app.terminate()
      app.launchArguments =
        ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        + widgetFaceArguments(state, mode: "light")
        + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
      app.launch()
      let large = element("widget-large", in: app)
      XCTAssertTrue(large.waitForExistence(timeout: Self.busyTimeout))
      let totals = large.descendants(matching: .any)
        .matching(NSPredicate(format: "label BEGINSWITH %@", "Today:")).firstMatch
      XCTAssertTrue(totals.exists, "Large totals dropped at xxLarge (\(state))")
      XCTAssertTrue(large.frame.contains(totals.frame), "Large totals overflow (\(state))")
    }
  }

  @MainActor
  private func lockLabels(_ composition: String) -> [(String, String)] {
    let idle = LockEstimateFixture.ahead.spokenLabel
    if composition == "placed" { return [("placed-estimate", idle)] }
    let prefix = "Next feed estimate. "
    return [
      ("gallery-estimate", idle),
      ("gallery-detail", idle),
      ("ahead", prefix + "Last feed 1 hour 48 minutes ago. Estimated feed at 12:58 PM."),
      ("past", prefix + "Last feed 3 hours 15 minutes ago. Estimated feed at 5:10 PM."),
      ("running", LockEstimateFixture.running.spokenLabel),
      ("none", LockEstimateFixture.none.spokenLabel),
      ("first-use", prefix + "No feed logged. No estimate."),
      ("old", prefix + "Last feed 14 hours 20 minutes ago. Estimated feed at 5:10 PM."),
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
          state == "running" ? "Feed in progress, 12 minutes" : "Last feed 2 hours 5 minutes ago"
        let times = "\(feed). Last diaper 45 minutes ago."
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
  private func captureQuickLogFaces(in app: XCUIApplication) {
    for fixture: QuickLogFixture in [.idle, .running, .both, .two, .four] {
      for mode in ["light", "dark"] {
        app.terminate()
        app.launchArguments =
          ["-qaJournal", UUID().uuidString, "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
          + quickLogFaceArguments(fixture, mode: mode)
        app.launch()
        for size in [HomeSize.small, .medium] {
          let face = element("widget-\(size.rawValue)", in: app)
          XCTAssertTrue(face.waitForExistence(timeout: Self.busyTimeout))
          XCTAssertEqual(fixture.observedButtons(in: face), fixture.buttons(for: size))
          let attachment = XCTAttachment(screenshot: face.screenshot())
          attachment.name = "widget-quick-log-\(size.rawValue)-\(fixture.rawValue)-\(mode)"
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

  @MainActor
  private func enableStoredEstimate(in app: XCUIApplication) {
    let settings = app.buttons["settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let enabled = app.switches["estimateEnabled"]
    XCTAssertTrue(enabled.waitForExistence(timeout: 10))
    let interval = app.buttons["feedInterval"]
    if !interval.exists { enabled.tap() }
    interval.tap()
    // A fresh save plus two hours lands inside the day line's estimate window.
    app.buttons["2 hours"].tap()
    app.buttons["settingsDone"].tap()
    app.terminate()
    app.launch()
  }

  @MainActor
  private func expectedEstimate(in app: XCUIApplication) throws -> String {
    let estimate = element("nextFeedEstimate", in: app)
    XCTAssertTrue(estimate.waitForExistence(timeout: 10))
    let text = estimate.label
    XCTAssertTrue(text.contains("Every 2 hours, from your setting"), text)
    let time = try XCTUnwrap(
      text.range(of: #"around \d{1,2}:\d{2}(?:\s*[AP]M)?"#, options: .regularExpression))
    return String(text[time]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  @MainActor
  private func assertPracticeWidget(
    in app: XCUIApplication, on springboard: XCUIApplication
  ) throws {
    XCUIDevice.shared.press(.home)
    try requireVisible(
      section("Nursing, left", on: springboard), "installed running widget",
      on: springboard, family: "large")
    let widgetPage = try homeWidgetPage(on: springboard)
    app.terminate()
    app.launchArguments += ["-syncPractice", "fake"]
    app.launch()
    let timeline = app.tabBars.buttons["Timeline"]
    XCTAssertTrue(timeline.waitForExistence(timeout: 10))
    timeline.tap()
    XCTAssertTrue(
      element("syncSummary", in: app).waitForExistence(timeout: 10), "Expected Practice")
    XCUIDevice.shared.press(.home)
    try showHomeWidgetPage(widgetPage, on: springboard)
    let practice = section("Practice", on: springboard)
    _ = practice.waitForExistence(timeout: 60)
    try requireVisible(
      practice, "Practice label after mode switch", on: springboard,
      family: "large", wait: false)
    try requireVisible(
      section("No entries yet.", on: springboard), "empty practice widget",
      on: springboard, family: "large")
    XCTAssertFalse(springboard.descendants(matching: .any)["widgetDayLine"].exists)
    let rows = [
      "Nursing", "Last feed", "Diaper", "Next feed estimate", "Last 12 hours", "by bottle",
    ]
    for row in rows {
      XCTAssertFalse(section(row, on: springboard).exists, row)
    }
  }

  @MainActor
  private func assertNoWidget(on springboard: XCUIApplication) {
    XCTAssertFalse(label("Care times", on: springboard).exists, "Care times already placed")
    XCTAssertFalse(section("Diaper", on: springboard).exists, "Care times already shows data")
    XCTAssertFalse(emptyWidget(on: springboard).exists, "Care times already placed without data")
  }

  @MainActor
  private func removeWidget(showing heading: String, on springboard: XCUIApplication) throws {
    let widget = section(heading, on: springboard)
    widget.press(forDuration: 1.5)
    try tap("Remove Widget", on: springboard, family: "home")
    try tap("Remove", on: springboard, family: "home")
    XCTAssertTrue(widget.waitForNonExistence(timeout: 10))
  }

  @MainActor
  private func capture(
    _ size: HomeSize, around: String?, on springboard: XCUIApplication, since seedStart: Date
  ) throws {
    let running = around == nil
    let feed = section(running ? "Nursing, left" : "Last feed, bottle", on: springboard)
    let diaper = section("Last diaper, wet", on: springboard)
    // WidgetKit can coalesce reloads after the journal save.
    _ = feed.waitForExistence(timeout: 60)
    try requireVisible(feed, "current feed", on: springboard, family: size.rawValue, wait: false)
    try requireVisible(diaper, "current diaper", on: springboard, family: size.rawValue)
    let widgets = springboard.icons.matching(
      NSPredicate(format: "identifier == %@ AND value == %@", "Changelog", "Widget"))
    let widget = try XCTUnwrap(
      widgets.allElementsBoundByIndex.first(where: \.isHittable), "No visible Changelog widget")
    let line = widget.descendants(matching: .any)["widgetDayLine"]
    try requireVisible(line, "day line", on: springboard, family: size.rawValue)
    XCTAssertEqual(
      section("by bottle", on: springboard).exists, size == .large, "Wrong widget gallery page")
    let estimate = section("Next feed estimate", on: springboard)
    XCTAssertTrue(feed.label.contains(running ? "elapsed" : "120 milliliters"), feed.label)
    // Must see the fresh journal, not the gallery fixture. SpringBoard can flatten sections.
    let age = try XCTUnwrap(diaper.label.firstMatch(of: /\b(just now|(\d+) minutes? ago)\b/))
    let minutes = try XCTUnwrap(Int(age.2 ?? "0"))
    XCTAssertLessThanOrEqual(minutes, min(44, Int(Date().timeIntervalSince(seedStart) / 60) + 1))
    let seconds = #"(?i)\b\d+\s*s(ec(ond)?s?)?\b"#
    for text in [feed.label, diaper.label] {
      XCTAssertNil(text.range(of: seconds, options: .regularExpression), text)
    }
    for mode in ["light", "dark"] {
      XCUIDevice.shared.appearance = mode == "light" ? .light : .dark
      settle()
      XCTAssertFalse(section("Practice", on: springboard).exists, "Expected the real journal")
      if let around, size != .small {
        try requireVisible(estimate, "next feed estimate", on: springboard, family: size.rawValue)
        let text = estimate.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(text.contains(around), "\(text) does not match Today: \(around)")
      } else {
        XCTAssertFalse(estimate.exists, "Unexpected estimate row")
      }
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = "widget-home-\(size.rawValue)-\(running ? "running" : "idle")-\(mode)"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  @MainActor
  private func emptyWidget(on springboard: XCUIApplication) -> XCUIElement {
    let predicate = NSPredicate(
      format: "label CONTAINS %@ OR label CONTAINS %@", "No entries yet.", "Unavailable")
    return springboard.descendants(matching: .any).matching(predicate).firstMatch
  }
}
