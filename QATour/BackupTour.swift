import XCTest

extension ShippedFlowsTests {
  @MainActor
  func backup(_ tour: QATour) {
    let app = tour.app
    tour.launch("light", extra: ["-qaBackupFixture", "YES"])
    tour.step("backup-export") {
      try tour.press(app.buttons["logDiaper"])
      try tour.press(app.buttons["Dirty"])
      try tour.require(tour.banner("Dirty diaper saved on this iPhone"))
      try openBackupExport(tour)
      try tour.require(tour.element("backupExportNotice"))
      try tour.require(app.buttons["backupShare"])
      try requireSingleCancel(tour)
    }
    tour.step("backup-share") {
      try tour.press(app.buttons["backupShare"])
      try tour.require(tour.labeled("Save to Files"))
    }
    shareOutcomes(tour)
    restore(tour)
    tour.launch("light", extra: ["-qaFailShare", "YES"])
    tour.step("backup-share-failed") {
      try openBackupExport(tour)
      try tour.press(app.buttons["backupShare"])
      try tour.require(tour.labeled("Couldn’t share the backup. Try again."))
      try tour.require(app.navigationBars["Export backup"])
      try requireSingleCancel(tour)
    }
  }

  @MainActor
  private func openBackupExport(_ tour: QATour) throws {
    try tour.press(tour.app.buttons["journalMenu"])
    try tour.press(tour.app.buttons["backupSettings"])
    try tour.press(tour.app.buttons["backupExport"])
  }

  @MainActor
  private func requireSingleCancel(_ tour: QATour) throws {
    let cancel = tour.app.buttons.matching(identifier: "backupCancel")
    try tour.require(cancel.firstMatch)
    try tour.check(cancel.count == 1 && cancel.firstMatch.label == "Cancel", "Expected one Cancel")
    try tour.check(!tour.app.buttons["backupDone"].exists, "Done visible on preview")
  }

  @MainActor
  private func shareOutcomes(_ tour: QATour) {
    let app = tour.app
    let saveToFiles = tour.labeled("Save to Files")
    tour.step("backup-share-cancelled") {
      let close = app.buttons.matching(
        NSPredicate(
          format: "(label == %@ OR label == %@) AND identifier != %@",
          "Close", "Cancel", "backupCancel")
      ).firstMatch
      try tour.press(close)
      try tour.check(saveToFiles.waitForNonExistence(timeout: 10), "Share sheet stayed open")
      try tour.check(
        app.buttons["backupShare"].wait(for: \.isHittable, toEqual: true, timeout: 10),
        "Export preview not available")
      try tour.check(!tour.element("backupResult").exists, "Cancel showed a share result")
    }
    tour.step("backup-shared") {
      try tour.press(app.buttons["backupShare"])
      try tour.press(saveToFiles)
      let save = app.navigationBars.buttons["Save"].firstMatch
      try tour.check(
        save.wait(for: \.isHittable, toEqual: true, timeout: 10), "Files Save not available")
      try tour.press(save)
      let result = tour.element("backupResult")
      try tour.check(result.waitForExistence(timeout: 15), "Share result not shown")
      try tour.check(result.label == "Backup shared.", "Unexpected share result")
      try tour.require(app.navigationBars["Journal backup"])
      try tour.require(app.buttons["backupDone"])
    }
  }

  @MainActor
  private func restore(_ tour: QATour) {
    let app = tour.app
    let settings = app.buttons["backupSettings"]
    let choose = app.buttons["backupImport"]
    let confirm = app.buttons["backupConfirm"]
    tour.step("backup-preview") {
      tour.relaunch()
      try tour.press(app.buttons["journalMenu"])
      try tour.press(settings)
      try tour.press(choose)
      let count = tour.element("backupCount")
      try tour.require(count)
      try tour.check(count.label == "2 events", "Wrong event count")
      try tour.require(tour.element("backupRange"))
      try tour.require(tour.element("backupMergeNotice"))
      try tour.require(confirm)
      try requireSingleCancel(tour)
    }
    tour.step("backup-cancel") {
      try tour.press(app.buttons["backupCancel"])
      try tour.check(
        app.navigationBars["Restore preview"].waitForNonExistence(timeout: 10)
          && !app.navigationBars["Journal backup"].exists, "Backup sheet stayed open")
      try tour.press(tour.tab("Timeline"))
      try tour.require(tour.row("Diaper, dirty"))
      try tour.check(tour.rows("").count == 1, "Cancel changed the journal")
    }

    tour.step("backup-restore") {
      try tour.press(tour.tab("Today"))
      try tour.press(app.buttons["journalMenu"])
      try tour.press(settings)
      try tour.press(choose)
      try tour.press(confirm)
      try tour.require(tour.labeled("Restored 2 events."))
    }
    tour.step("backup-import-again") {
      try tour.press(choose)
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
}

extension QATourTests {
  @MainActor
  func backupSheets() {
    launch(
      mode,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaBackupFixture", "YES",
        "-bottleVolumeUnit", "milliliters", "-growthUnits", "metric",
      ])
    step("backup-export-sheet", flow: "backup") {
      press(app.buttons["logDiaper"])
      press(app.buttons["Dirty"])
      assertSaved("Dirty diaper saved on this iPhone")
      press(app.buttons["journalMenu"])
      press(app.buttons["backupSettings"])
      press(app.buttons["backupExport"])
      XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: 10))
      XCTAssertEqual(element("backupCount").label, "1 event")
      try assertPalette(mode)
    }
    app.terminate()
    app.launch()
    step("backup-restore-sheet", flow: "backup") {
      press(app.buttons["journalMenu"])
      press(app.buttons["backupSettings"])
      press(app.buttons["backupImport"])
      XCTAssertTrue(app.buttons["backupConfirm"].waitForExistence(timeout: 10))
      XCTAssertEqual(element("backupCount").label, "2 events")
      try assertPalette(mode)
    }
  }
}
