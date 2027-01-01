import XCTest

extension ShippedFlowsTests {
  @MainActor
  func backup(_ tour: QATour) {
    let app = tour.app
    tour.launch("light", extra: ["-qaBackupFixture", "YES"])
    tour.step("backup-export") {
      try tour.press(app.buttons["logDiaper"])
      app.saveDiaper("Dirty")
      try tour.require(tour.banner("Dirty diaper saved"))
      try openBackupExport(tour)
      try tour.require(tour.element("backupExportNotice"))
      try tour.require(app.buttons["backupShare"])
      try requireBackupExit("backupCancel", on: "Export backup", tour)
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
      try requireBackupExit("backupCancel", on: "Export backup", tour)
    }
    restoreStart(tour)
    backupWorking(tour)
  }

  @MainActor
  private func openBackupExport(_ tour: QATour) throws {
    try tour.press(tour.app.buttons["settings"])
    try tour.pressSettingsAction("settingsExport")
  }

  @MainActor
  private func requireBackupExit(_ expected: String?, on title: String, _ tour: QATour) throws {
    let bar = tour.app.navigationBars[title]
    try tour.require(bar)
    let exits = bar.buttons.allElementsBoundByIndex.filter(\.isHittable)
    try tour.check(exits.count == (expected == nil ? 0 : 1), "Wrong exit count on \(title)")
    if expected == "back" {
      try tour.check(
        exits.first?.identifier != "backupCancel" && exits.first?.identifier != "backupDone",
        "Expected the navigation Back button")
    } else if let expected {
      try tour.check(exits.first?.identifier == expected, "Wrong exit on \(title)")
    }
  }

  @MainActor
  private func restoreStart(_ tour: QATour) {
    tour.launch("light")
    let app = tour.app
    tour.step("backup-restore-start") {
      try tour.press(app.buttons["settings"])
      try tour.pressSettingsAction("settingsRestore")
      try tour.press(app.buttons["Cancel"])
      try tour.require(app.buttons["backupImport"])
      try requireBackupExit("back", on: "Restore backup", tour)
      tour.preserveEvidence(audit: false)
      try tour.press(app.navigationBars["Restore backup"].buttons.firstMatch)
      try tour.require(app.scrollViews["settingsScroll"])
    }
  }

  @MainActor
  private func backupWorking(_ tour: QATour) {
    tour.launch("light", extra: ["-qaSlowBackup", "YES"])
    let app = tour.app
    let title = "Export backup"
    tour.step("backup-working") {
      try openBackupExport(tour)
      try tour.press(app.buttons["qaBackupOpenToday"])
      try requireBusyBackup(title, tour)
      try tour.check(
        tour.tab("Today").wait(for: \.isSelected, toEqual: true, timeout: 20),
        "Today did not open after the backup")
      try tour.press(app.buttons["settings"])
      try tour.check(
        app.buttons["backupShare"].waitForExistence(timeout: 20),
        "The Open Today request took the finished backup away")
      try tour.press(app.buttons["backupShare"])
      try requireBusyBackup(title, tour)
      try tour.check(tour.labeled("Save to Files").waitForExistence(timeout: 20), "No share sheet")
    }
  }

  @MainActor
  private func requireBusyBackup(_ title: String, _ tour: QATour) throws {
    let app = tour.app
    let progress = tour.element("backupProgress")
    try tour.require(progress)
    try requireBackupExit(nil, on: title, tour)
    let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.4))
    let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
    left.press(forDuration: 0.05, thenDragTo: right)
    app.navigationBars[title].swipeDown()
    try tour.check(progress.exists, "A gesture left backup while work was in flight")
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
      try requireBackupExit("backupDone", on: "Journal backup", tour)
    }
  }

  @MainActor
  private func restore(_ tour: QATour) {
    let app = tour.app
    let settings = app.buttons["settings"]
    let confirm = app.buttons["backupConfirm"]
    tour.step("backup-preview") {
      tour.relaunch()
      try tour.press(settings)
      try tour.pressSettingsAction("settingsRestore")
      try checkRestorePreview(tour)
      try tour.require(tour.element("backupRange"))
      try tour.require(tour.element("backupMergeNotice"))
      try requireBackupExit("backupCancel", on: "Restore preview", tour)
    }
    tour.step("restore-via-settings-cancel") {
      try tour.press(app.buttons["backupCancel"])
      try tour.check(
        confirm.waitForNonExistence(timeout: 10), "Cancel did not dismiss the preview")
      try tour.press(app.buttons["todayTab"])
      tour.app.showEntries()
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
      try requireBackupExit("back", on: "Restore backup", tour)
    }
    tour.step("backup-import-again") {
      try tour.press(app.buttons["backupImport"])
      try checkRestorePreview(tour)
      try tour.press(confirm)
      try tour.require(tour.labeled("Already up to date."))
      try requireBackupExit("back", on: "Restore backup", tour)
    }
    tour.step("backup-persisted") {
      tour.relaunch()
      tour.app.showEntries()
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

extension QATourTests {
  @MainActor
  func backupSheets() {
    launch(
      mode,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaBackupFixture", "YES",
        "-qaCompleteBackupShare", "YES",
        "-bottleVolumeUnit", "milliliters", "-growthUnits", "metric",
      ])
    step("backup-export-sheet", flow: "backup") {
      press(app.buttons["logDiaper"])
      app.saveDiaper("Dirty")
      assertSaved("Dirty diaper saved")
      openBackupFromSettings("settingsExport")
      XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: 10))
      XCTAssertEqual(element("backupCount").label, "1 event")
      try assertPalette(mode)
    }
    step("backup-share-result", flow: "backup") {
      press(app.buttons["backupShare"])
      let bar = app.navigationBars["Journal backup"]
      XCTAssertTrue(bar.waitForExistence(timeout: 10))
      XCTAssertEqual(
        bar.buttons.allElementsBoundByIndex.filter(\.isHittable).map(\.label), ["Done"])
      try assertPalette(mode)
    }
    app.terminate()
    app.launch()
    step("backup-restore-sheet", flow: "backup") {
      openBackupFromSettings("settingsRestore")
      XCTAssertTrue(app.buttons["backupConfirm"].waitForExistence(timeout: 10))
      XCTAssertEqual(element("backupCount").label, "2 events")
      try assertPalette(mode)
    }
    step("backup-restore-result", flow: "backup") {
      press(app.buttons["backupConfirm"])
      assertBackupBackOnly("Restore backup")
      try assertPalette(mode)
    }
  }

  @MainActor
  func assertBackupBackOnly(_ title: String) {
    let bar = app.navigationBars[title]
    XCTAssertTrue(bar.waitForExistence(timeout: 10))
    XCTAssertEqual(bar.buttons.allElementsBoundByIndex.filter(\.isHittable).count, 1)
    XCTAssertFalse(app.buttons["backupCancel"].isHittable)
    XCTAssertFalse(app.buttons["backupDone"].isHittable)
  }

  @MainActor
  func archivePreview() {
    step("caregiver-archive-export", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      pressSettingsRow("settingsExport")
      XCTAssertTrue(app.buttons["backupArchivedEntries"].waitForExistence(timeout: 10))
      assertBackupBackOnly("Export backup")
      press(app.buttons["backupArchivedEntries"])
      XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: 5))
      XCTAssertEqual(element("backupCount").label, "132 events")
      for day in ["Jan 3", "Jan 5"] {
        XCTAssertTrue(element("backupRange").label.contains(day))
      }
    }
  }

  @MainActor
  func openBackupFromSettings(_ id: String) {
    press(app.buttons["settings"])
    pressSettingsRow(id)
  }

  @MainActor
  func pressSettingsRow(_ id: String) {
    let scroll = app.scrollViews["settingsScroll"]
    let row = app.buttons[id]
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    for _ in 0..<4 where !app.canTap(row) { scroll.swipeUp() }
    press(row)
  }
}
