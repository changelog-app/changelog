import XCTest

extension ShippedFlowsTests {
  @MainActor
  func backup(_ tour: QATour) {
    let app = tour.app
    tour.launch("light", extra: ["-qaBackupFixture", "YES"])
    let settings = app.buttons["settings"]
    tour.step("backup-export") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Dirty"])
      try tour.require(tour.banner("Dirty diaper saved on this iPhone"))
      try tour.press(settings)
      try tour.pressSettingsAction("settingsExport")
      try tour.require(tour.element("backupExportNotice"))
      try tour.require(app.buttons["backupShare"])
    }
    tour.step("backup-share") {
      try tour.press(app.buttons["backupShare"])
      try tour.require(tour.labeled("Save to Files"))
    }
    restore(tour)
  }

  @MainActor
  private func restore(_ tour: QATour) {
    let app = tour.app
    let settings = app.buttons["settings"]
    let confirm = app.buttons["backupConfirm"]
    tour.step("backup-preview") {
      // Leave the system share sheet without choosing a destination.
      tour.relaunch()
      try tour.press(settings)
      try tour.pressSettingsAction("settingsRestore")
      try checkRestorePreview(tour)
      try tour.require(tour.element("backupRange"))
      try tour.require(tour.element("backupMergeNotice"))
    }
    tour.step("restore-via-settings-cancel") {
      try tour.press(app.buttons["backupCancel"])
      try tour.check(
        confirm.waitForNonExistence(timeout: 5), "Cancel did not dismiss the preview")
      try tour.press(app.navigationBars["Restore backup"].buttons.firstMatch)
      try tour.press(app.buttons["settingsDone"])
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Diaper, dirty"))
      try tour.check(tour.rows("").count == 1, "Cancel changed the journal")
    }
    tour.step("restore-via-settings-confirm") {
      try tour.press(tour.tab("Today"))
      try tour.press(settings)
      try tour.pressSettingsAction("settingsRestore")
      try checkRestorePreview(tour)
      try tour.press(confirm)
      try tour.require(tour.labeled("Restored 2 events."))
    }
    tour.step("backup-import-again") {
      try tour.press(app.buttons["backupImport"])
      try checkRestorePreview(tour)
      try tour.press(confirm)
      try tour.require(tour.labeled("Already up to date."))
    }
    tour.step("backup-persisted") {
      tour.relaunch()
      try tour.press(tour.tab("Timeline"))
      for prefix in ["Diaper, dirty", "Diaper, wet", "Note: Sample journal note"] {
        try tour.require(tour.row(prefix))
        try tour.check(tour.rows(prefix).count == 1, "Expected one \(prefix)")
      }
    }
  }

  @MainActor
  private func checkRestorePreview(_ tour: QATour) throws {
    try tour.require(tour.app.navigationBars["Restore preview"])
    let count = tour.element("backupCount")
    try tour.require(count)
    try tour.check(count.label == "2 events", "Wrong event count")
    try tour.require(tour.app.buttons["backupConfirm"])
  }
}
