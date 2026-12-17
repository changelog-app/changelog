import XCTest

extension ShippedFlowsTests {
  @MainActor
  func settings(_ tour: QATour) {
    let app = tour.app
    let gear = app.buttons["settings"]
    let estimate = app.buttons["nextFeedEstimate"]
    let enabled = app.switches["estimateEnabled"]
    let interval = app.buttons["feedInterval"]
    let done = app.buttons["settingsDone"]

    tour.launch("light", interval: nil, hour: "12")
    tour.step("settings-gear") {
      try tour.require(app.navigationBars["Today"])
      try tour.require(gear)
      try tour.check(gear.isHittable && gear.label == "Settings", "Settings gear unavailable")
    }
    tour.step("estimate-off") {
      try tour.require(estimate)
      try tour.reveal([estimate])
      try tour.check(
        estimate.label.contains("Open Settings to turn it on."), "Estimate link missing")
    }
    tour.step("settings-estimate") {
      try tour.press(estimate)
      try tour.require(app.navigationBars["Settings"])
      try tour.check(enabled.isHittable, "Estimate toggle is not visible on entry")
      try tour.press(enabled)
      try tour.press(interval)
      try tour.press(app.buttons["2 h 30 min"])
      try tour.press(done)
      try tour.require(tour.labeled("Next feed estimate: after the first feed"))
      try tour.press(app.buttons["logBottle"])
      try tour.press(app.buttons["Formula"])
      try tour.press(app.buttons["amountChip120"])
      try tour.press(app.buttons["saveBottle"])
      try tour.require(tour.banner("Bottle saved on this iPhone"))
      tour.relaunch()
      let around = tour.element("nextFeedEstimate")
      try tour.require(around)
      try tour.check(around.label.contains("Every 2 h 30 min"), "Feed interval did not persist")
      try tour.press(gear)
      try tour.press(enabled)
      try tour.check(!interval.exists, "Interval is visible with the estimate off")
      try tour.press(done)
      try tour.require(estimate)
    }

  }
}

extension QATourTests {
  @MainActor
  func captureSettings(_ mode: Mode) {
    launch(mode, arguments: ["-nextFeedIntervalMinutes", "150"])
    step("settings", flow: "settings") {
      press(app.buttons["settings"])
      XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.switches["estimateEnabled"].isHittable)
      XCTAssertTrue(app.buttons["feedInterval"].exists)
      try assertPalette(mode)
    }
    step("settings-about", flow: "settings") {
      let copy = app.buttons["copyDiagnostics"]
      let scroll = app.scrollViews["settingsScroll"]
      XCTAssertTrue(scroll.waitForExistence(timeout: 10))
      for _ in 0..<6 where !copy.isHittable { scroll.swipeUp() }
      press(copy)
      XCTAssertTrue(element("appVersion").exists)
      XCTAssertTrue(app.staticTexts["Diagnostics copied."].exists)
    }
  }
}
