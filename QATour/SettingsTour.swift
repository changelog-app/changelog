import UIKit
import XCTest
import notify

extension ShippedFlowsTests {
  @MainActor
  func practiceWidgetFaces(_ tour: QATour) {
    for mode in tour.modesIncludingAX5 {
      tour.launch(
        mode,
        extra: [
          "-qaWidgetAppearance", mode == "ax5" ? "light" : mode,
          "-qaNow", "2026-01-05T03:05",
        ])
      tour.step("widget-practice-times", audit: true, flow: "widget") {
        for id in ["smallWidgetFace", "lockWidgetFace"] {
          let widget = tour.element(id)
          try tour.require(widget)
          let fields =
            id == "smallWidgetFace"
            ? ["Practice", "Last feed", "5 minutes ago", "Last diaper", "16 minutes ago"]
            : ["Practice. Last feed 5 minutes ago. Last diaper 16 minutes ago."]
          for field in fields {
            try tour.check(widget.label.contains(field), "\(id) lacks \(field)")
          }
          for field in [
            "pump", "bottle", "nursing", "left", "right", "mL", "milliliters", "oz", "milk",
            "formula", "wet", "dirty", "mixed", "total", "feeds", "diapers", "note",
            "Last 12 hours", "Updated",
          ] {
            try tour.check(!widget.label.localizedCaseInsensitiveContains(field), "\(id): \(field)")
          }
        }
        tour.note =
          "Lock Screen: check both heads above the Practice capsule, with only the axis and now dot."
          + " VoiceOver reads both times and Practice in one stop."
          + " On device, install both Care widgets with Sync practice entries active. Cold launch,"
          + " save a feed or diaper, go Home and lock immediately. Check that old times stay"
          + " until new times appear, with no empty Practice face."
      }
    }
    lockScreenWidgets(tour)
  }

  @MainActor
  func widgetLatestFeed(_ tour: QATour) {
    tour.launch(
      "light", interval: nil,
      extra: automaticEstimateArguments + ["-qaWidget", "YES"])
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    var around = ""
    tour.step("widget-latest-feed") {
      let app = tour.app
      try tour.require(app.buttons["logBottle"])
      XCUIDevice.shared.press(.home)
      try addHomeWidget(.medium, on: springboard)
      let empty = section("No entries yet.", on: springboard)
      try tour.check(empty.waitForExistence(timeout: 30), "Installed widget did not start empty")

      app.activate()
      try selectWidgetVolume("Milliliters", tour)
      try tour.press(app.buttons["logBottle"])
      let formula = app.buttons["Formula"]
      if !formula.isSelected { try tour.press(formula) }
      try tour.press(app.buttons["amountChip120"])
      let savedAfter = Date()
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved"))
      let todayFeed = tour.element("lastFeed")
      try tour.require(todayFeed)
      try tour.check(todayFeed.label.contains("120"), "Today did not show the saved bottle")
      around = try learningEstimateTime(tour)

      let note = "Sample widget note"
      try tour.press(app.buttons["logAnything"])
      try tour.press(app.buttons["logPicker.note"])
      let field = tour.element("noteText")
      try tour.press(field)
      field.typeText(note)
      try tour.press(app.buttons["entrySave"])
      try tour.require(tour.banner("Note saved"))

      XCUIDevice.shared.press(.home)
      let feed = section("Last feed, bottle, 120 milliliters", on: springboard)
      try tour.check(feed.waitForExistence(timeout: 60), "Installed widget did not show the feed")
      try tour.check(!empty.exists, "Widget still shows an empty journal")
      let age = feed.label.firstMatch(of: /\b(just now|(\d+) minutes? ago)\b/)
      let minutes = age.flatMap { Int($0.2 ?? "0") }
      let elapsed = Int(Date().timeIntervalSince(savedAfter) / 60)
      try tour.check(
        minutes.map { $0 <= elapsed } == true, "Expected recent feed time: \(feed.label)")
      let privateDetails = springboard.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@ OR label CONTAINS[c] %@", note, "formula"))
      try tour.check(!privateDetails.firstMatch.exists, "Widget exposed a milk type or note")
    }
    tour.step("widget-estimate-learning") {
      try checkWidgetEstimate(tour, on: springboard, expected: around)
    }
    widgetVolumeChange(tour, on: springboard)
  }

  @MainActor
  private func widgetVolumeChange(_ tour: QATour, on springboard: XCUIApplication) {
    tour.step("widget-volume-change") {
      let page = try homeWidgetPage(on: springboard)
      tour.app.activate()
      try selectWidgetVolume("Fluid ounces", tour)
      XCUIDevice.shared.press(.home)
      try showHomeWidgetPage(page, on: springboard)
      let feed = section("Last feed, bottle, 4.06 fluid ounces", on: springboard)
      try tour.check(feed.waitForExistence(timeout: 60), "Widget did not update its unit")
    }
  }

  @MainActor
  private func selectWidgetVolume(_ unit: String, _ tour: QATour) throws {
    try tour.press(tour.app.buttons["settings"])
    try tour.pressSettingsAction(unit)
    try tour.press(tour.app.buttons["settingsDone"])
  }

  @MainActor
  private func learningEstimateTime(_ tour: QATour) throws -> String {
    let estimate = tour.element("nextFeedEstimate")
    try tour.require(estimate)
    let spoken = estimate.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    try tour.check(spoken.contains("Using 3 hours as a fallback."), spoken)
    let time = try XCTUnwrap(spoken.firstMatch(of: /around \d{1,2}:\d{2} [AP]M/))
    return String(time.output)
  }

  @MainActor
  private func checkWidgetEstimate(
    _ tour: QATour, on springboard: XCUIApplication, expected: String
  ) throws {
    let estimate = section("Next feed estimate", on: springboard)
    try tour.check(estimate.waitForExistence(timeout: 60), "No automatic estimate on widget")
    let spoken = estimate.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    try tour.check(!expected.isEmpty && spoken.contains(expected), "\(spoken) expected \(expected)")
  }

  @MainActor
  func widgetLinks(_ tour: QATour) throws {
    let app = tour.app
    try tour.check(tour.tab("Timeline").isSelected, "Expected Timeline before widget URL")
    XCUIDevice.shared.press(.home)
    app.open(try XCTUnwrap(URL(string: "changelog://today?extra=1")))
    try tour.require(app.navigationBars["Timeline"])
    try tour.check(tour.tab("Timeline").isSelected, "Unexpected widget URL changed tabs")
    let url = try XCTUnwrap(URL(string: "changelog://today"))
    XCUIDevice.shared.press(.home)
    app.open(url)
    try tour.require(app.buttons["logBottle"])
    try tour.check(tour.tab("Today").isSelected, "Widget URL did not select Today")
    try tour.press(app.buttons["settings"])
    let done = app.buttons["settingsDone"]
    try tour.require(done)
    XCUIDevice.shared.press(.home)
    app.open(url)
    try tour.check(done.waitForNonExistence(timeout: 10), "Widget URL left Settings open")
    try tour.press(app.buttons["logBottle"])
    try tour.press(app.buttons["Milliliters"])
    try tour.press(app.buttons["amountChip120"])
    XCUIDevice.shared.press(.home)
    app.open(url)
    let amount = tour.element("amountValue")
    try tour.require(amount)
    try tour.check((amount.value as? String)?.contains("120") == true, "Bottle draft changed")
    try tour.press(app.buttons["Cancel"])
    try tour.require(app.buttons["logBottle"])
  }
}

extension ShippedFlowsTests {
  @MainActor
  func settings(_ tour: QATour) {
    let app = tour.app
    let gear = app.buttons["settings"]
    let enabled = app.switches["estimateEnabled"]
    let interval = app.buttons["feedInterval"]
    let done = app.buttons["settingsDone"]

    customize(tour)
    settingsAndBottleAtChangingTextSizes(tour)
    tour.launch("light", interval: nil, hour: "12")
    tour.step("settings-gear") {
      try tour.require(app.navigationBars["Today"])
      try tour.require(gear)
      try tour.check(gear.isHittable && gear.label == "Settings", "Settings gear unavailable")
      try tour.check(!tour.element("versionFooter").exists, "Version is still on Today")
    }
    tour.step("settings-open") {
      try tour.press(gear)
      try tour.require(app.navigationBars["Settings"])
      try tour.require(enabled)
      if interval.exists { try tour.pressSettingsAction("estimateEnabled") }
    }
    estimateOffTap(tour, fromSettings: true)
    enableEstimate(tour)
    tour.launch("ax5", hour: "12")
    estimateOffTap(tour)
  }

  @MainActor
  private func enableEstimate(_ tour: QATour) {
    let app = tour.app
    let interval = app.buttons["feedInterval"]
    tour.step("settings-estimate-on") {
      try tour.check(!interval.exists, "Interval is visible before enabling the estimate")
      try tour.pressSettingsAction("estimateEnabled")
      try tour.require(interval)
      try tour.check(
        (interval.value as? String)?.hasPrefix("Automatic. Estimates the next feed") == true,
        "Automatic explanation missing from the interval value")
      try tour.pressSettingsAction("feedInterval")
      try tour.require(app.buttons["Automatic"])
      try tour.press(app.buttons["2 hours 30 minutes"])
      try tour.check(
        (interval.value as? String)?.contains("Estimates the next feed") == false,
        "Automatic explanation still spoken after fixed override")
      try tour.press(app.buttons["settingsDone"])
      try tour.require(tour.labeled("Next feed estimate: after the first feed"))
      try tour.press(app.buttons["logBottle"])
      try tour.press(app.buttons["Formula"])
      try tour.press(app.buttons["amountChip120"])
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved"))
      tour.relaunch()
      let around = tour.element("nextFeedEstimate")
      try tour.require(around)
      try tour.reveal([around])
      try tour.check(around.label.hasPrefix("Next feed estimate: around "), "Estimate is not on")
      try tour.check(
        around.label.contains("Every 2 hours 30 minutes, from your setting"),
        "Feed interval did not persist")
    }
  }

  @MainActor
  private func settingsAndBottleAtChangingTextSizes(_ tour: QATour) {
    let app = tour.app
    tour.launch(
      "light",
      extra: [
        "-qaTestDynamicType", "YES", "-bottleVolumeUnit", "milliliters",
        "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
      ])
    tour.step("settings-text-size") {
      try tour.requireProbe("size=large;")
      try tour.press(app.buttons["settings"])
      try tour.require(app.navigationBars["Settings"])
      try tour.pressSettingsAction("settingsCaregivers")
      let caregivers = app.navigationBars["Caregivers"]
      try tour.require(caregivers)
      for size in ["accessibility1", "large"] {
        try changeTextSize(size, in: tour)
        try tour.require(caregivers)
      }
      try tour.press(caregivers.buttons.firstMatch)
      try tour.require(app.navigationBars["Settings"])
    }
    tour.step("bottle-text-size") {
      if app.navigationBars["Settings"].exists { try tour.press(app.buttons["settingsDone"]) }
      try changeTextSize("large", in: tour)
      try tour.press(app.buttons["logBottle"])
      let clear = app.buttons["Clear amount"]
      if clear.exists { try tour.press(clear) }
      try tour.press(tour.element("amountValue"))
      let field = app.textFields["bottleAmount"]
      try tour.press(field)
      field.typeText("75")
      try tour.press(app.buttons["Done"])
      let amount = tour.element("amountValue")
      try tour.require(amount)
      try tour.check(amount.value as? String == "75 milliliters", "Bottle draft wasn't entered")
      for size in ["accessibility1", "large"] {
        try changeTextSize(size, in: tour)
        try tour.require(app.navigationBars["Bottle"])
        try tour.require(amount)
        try tour.check(amount.value as? String == "75 milliliters", "Bottle draft changed")
      }
    }
  }

  @MainActor
  private func changeTextSize(_ size: String, in tour: QATour) throws {
    // In the running app: `XCUIApplication.open(_:)` relaunches it and closes every sheet (#455 run 50566378877).
    notify_post("com.kivarsha.changelog.qa-text-size.\(size)")
    try tour.requireProbe("size=\(size);")
  }

  @MainActor
  private func estimateOffTap(_ tour: QATour, fromSettings: Bool = false) {
    let app = tour.app
    let estimate = app.buttons["nextFeedEstimate"]
    tour.step("estimate-off-tap") {
      if fromSettings { try tour.press(app.buttons["settingsDone"]) }
      try tour.require(estimate)
      try tour.reveal([estimate])
      try tour.check(
        estimate.label.contains("Next feed estimate is off")
          && estimate.label.contains("Turn it on in Settings."), "Estimate link missing")
      try tour.check(
        estimate.frame.height >= 44 && estimate.frame.width >= 44, "Tap target too small")
      try tour.press(estimate)
      try tour.require(app.navigationBars["Settings"])
      try tour.require(
        app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Next feed estimate"))
          .firstMatch)
      let enabled = app.switches["estimateEnabled"]
      try tour.require(enabled)
      try tour.check(enabled.isHittable, "Estimate toggle is not visible on entry")
      tour.note = "Manual VoiceOver check: double-tap the off card; expect focus on the toggle."
    }
  }

}

extension QATourTests {
  @MainActor
  func captureSettings(_ mode: Mode) {
    launch(
      mode,
      arguments: [
        "-nextFeedEstimateMode", "automatic", "-nextFeedIntervalMinutes", "180",
        "-qaJournal", UUID().uuidString, "-qaAboutBackup", "absent",
      ])
    step("settings", flow: "settings") {
      press(app.buttons["settings"])
      XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["settingsAccount"].isHittable)
      XCTAssertGreaterThanOrEqual(app.buttons["settingsAccount"].frame.height, 56)
      XCTAssertEqual(app.buttons["nightPalette"].label, "Night palette")
      let caregivers = app.buttons.matching(identifier: "settingsCaregivers")
        .matching(NSPredicate(format: "value CONTAINS %@", "Practice · Not sharing · Not started"))
      XCTAssertTrue(caregivers.firstMatch.waitForExistence(timeout: 10))
      XCTAssertGreaterThanOrEqual(app.switches["estimateEnabled"].frame.height, 44)
      XCTAssertEqual(app.buttons["feedInterval"].label, "Feed interval")
      XCTAssertFalse(app.switches["syncEnabled"].exists)
      try assertPalette(mode)
    }
    step("settings-about", flow: "settings") {
      let copy = app.buttons["copyDiagnostics"]
      let scroll = app.scrollViews["settingsScroll"]
      XCTAssertTrue(scroll.waitForExistence(timeout: 10))
      for _ in 0..<12 where !copy.isHittable { scroll.swipeUp() }
      press(copy)
      XCTAssertTrue(element("versionFooter").exists)
      XCTAssertEqual(element("diagnosticsSync").value as? String, "Off")
      XCTAssertFalse(element("lastBackupShared").exists)
      XCTAssertTrue(app.staticTexts["Diagnostics copied."].exists)
    }
    if mode == .light { captureSharedAbout() }
  }

  @MainActor
  private func captureSharedAbout() {
    launch(
      .light,
      arguments: [
        "-syncPractice", "fake", "-qaJournal", UUID().uuidString, "-qaAboutBackup", "present",
        "-qaNow", "2026-12-16T21:12",
      ])
    step("settings-about-shared", flow: "settings") {
      press(app.buttons["settings"])
      let scroll = app.scrollViews["settingsScroll"]
      let backup = element("lastBackupShared")
      XCTAssertTrue(scroll.waitForExistence(timeout: 10))
      for _ in 0..<12 where !backup.isHittable { scroll.swipeUp() }
      XCTAssertTrue(backup.isHittable)
      XCTAssertEqual(backup.label, "Last backup shared")
      XCTAssertFalse((backup.value as? String ?? "").isEmpty)
      XCTAssertEqual(element("diagnosticsSync").value as? String, "Off")
    }
  }
}
