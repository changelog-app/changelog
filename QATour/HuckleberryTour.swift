import XCTest

extension ShippedFlowsTests {
  @MainActor
  func huckleberry(_ tour: QATour) {
    let app = tour.app
    tour.launch("light", extra: ["-qaImportFixture", "YES"])
    let count = tour.element("huckleberryCount")
    let confirm = app.buttons["huckleberryConfirm"]
    let cancel = app.buttons["huckleberryCancel"]
    func openPreview() throws {
      if !app.buttons["settingsDone"].isHittable { try tour.press(app.buttons["settings"]) }
      try tour.pressSettingsAction("huckleberryImport")
      try tour.require(count)
    }
    func pressPreviewButton(_ button: XCUIElement) throws {
      let scroll = app.scrollViews.firstMatch
      for _ in 0..<4 where !button.isHittable { scroll.swipeUp() }
      try tour.press(button)
    }
    tour.step("huckleberry-preview") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Dirty"])
      try tour.require(tour.banner("Dirty diaper saved on this iPhone"))
      try openPreview()
      try checkHuckleberryPreview(tour)
    }
    tour.step("huckleberry-cancel") {
      try pressPreviewButton(cancel)
      try tour.press(app.buttons["settingsDone"])
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Diaper, dirty"))
      try tour.check(tour.rows("").count == 1, "Preview or cancel changed the journal")
    }
    tour.step("huckleberry-import") {
      try tour.press(tour.tab("Today"))
      try openPreview()
      try pressPreviewButton(confirm)
      try tour.require(tour.labeled("Imported 2 entries."))
    }
    tour.step("huckleberry-reimport") {
      try tour.press(app.buttons["backupDone"])
      try openPreview()
      try tour.check(count.label == "0 entries to import", "Repeat import found new entries")
      try tour.require(tour.labeled("Already in journal: 2"))
      try tour.require(confirm)
      try tour.check(!confirm.isEnabled, "Repeat import enabled confirmation")
    }
    tour.step("huckleberry-persisted") {
      try checkHuckleberryPersistence(tour)
    }
  }

  @MainActor
  private func checkHuckleberryPersistence(_ tour: QATour) throws {
    tour.relaunch()
    try tour.press(tour.tab("Timeline"))
    for prefix in ["Diaper, dirty", "Diaper, mixed", "Note: Sample import note"] {
      try tour.require(tour.row(prefix))
    }
    try tour.check(tour.rows("").count == 3, "Import added extra entries")
  }

  @MainActor
  private func checkHuckleberryPreview(_ tour: QATour) throws {
    let count = tour.element("huckleberryCount")
    try tour.check(count.label == "2 entries to import", "Wrong import count")
    try tour.check(tour.element("huckleberryRange").label == "Jan 5, 2026", "Wrong import date")
    for label in [
      "Diapers: 1", "Notes: 1", "Duplicate rows: 1", "Unfinished feeds: 1",
      "Diaper sizes: 1", "Diaper colors: 1", "Diaper consistencies: 1",
    ] {
      try tour.require(tour.labeled(label))
    }
  }
}
