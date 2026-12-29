import XCTest

extension ShippedFlowsTests {
  private var newerHeadline: String { "1 entry needs a newer version of Changelog." }

  @MainActor
  func requireNewerNotice(_ tour: QATour) throws {
    let notice = tour.element("newerEntriesNotice")
    // It stands above the newest day and leaves the List's tree off screen.
    for _ in 0..<4 where !notice.exists {
      let start = tour.app.timelineList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    try tour.require(notice)
    let expected = "\(newerHeadline) Update the app to see everything."
    try tour.check(notice.label == expected, notice.label)
    try tour.check(!tour.app.staticTexts[XCUIApplication.emptyLog].exists, "False empty prompt")
  }

  @MainActor
  func newerEntries(_ tour: QATour) {
    let app = tour.app
    let link = app.buttons["settingsCaregivers"]
    tour.step("newer-timeline", flow: "timeline") {
      tour.relaunch()
      tour.app.showEntries()
      try requireNewerNotice(tour)
      try tour.require(tour.row("Diaper, dirty"))
    }
    tour.step("newer-settings", flow: "settings") {
      try tour.press(tour.tab("Today"))
      try tour.press(app.buttons["settings"])
      try tour.require(link)
      let value = (link.value as? String ?? "").split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
      let notice = "\(newerHeadline) Update the app to see everything."
      try tour.check(
        value.hasSuffix(notice) && value.components(separatedBy: notice).count == 2, value)
    }
    tour.step("newer-caregivers", flow: "caregivers") {
      try tour.pressSettingsAction("settingsCaregivers")
      try requireNewerNotice(tour)
      try tour.check(!app.buttons["caregiverSyncStatus"].exists, "Sync link while sharing is off")
    }
    tour.step("newer-export", flow: "backup") {
      try tour.press(app.navigationBars["Caregivers"].buttons.firstMatch)
      try tour.pressSettingsAction("settingsExport")
      let result = tour.element("backupResult")
      try tour.require(result)
      try tour.check(result.label.hasPrefix(newerHeadline), result.label)
      try tour.check(result.label.hasSuffix("No file was created."), result.label)
      try tour.check(!app.buttons["backupShare"].exists, "Partial backup offered")
      try tour.check(!tour.element("backupCount").exists, "Partial preview shown")
    }
  }
}
