import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testBackupExportLight() throws { try captureBackup(.export, palette: .light) }

  @MainActor
  func testBackupRestoreLight() throws { try captureBackup(.restore, palette: .light) }

  @MainActor
  func testBackupExportDark() throws { try captureBackup(.export, palette: .dark) }

  @MainActor
  func testBackupRestoreDark() throws { try captureBackup(.restore, palette: .dark) }

  @MainActor
  func testBackupExportNight() throws { try captureBackup(.export, palette: .night) }

  @MainActor
  func testBackupRestoreNight() throws { try captureBackup(.restore, palette: .night) }

  @MainActor
  func testBackupHuckleberryLight() throws { try captureHuckleberry(.light) }

  @MainActor
  func testBackupHuckleberryDark() throws { try captureHuckleberry(.dark) }

  @MainActor
  func testBackupHuckleberryNight() throws { try captureHuckleberry(.night) }

  @MainActor
  private func captureHuckleberry(_ palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaImportFixture", "YES", "-AppleLocale", "en_US",
      ])
    openSettingsAction("huckleberryImport", in: app)
    let scroll = app.scrollViews.containing(.button, identifier: "huckleberryConfirm").firstMatch
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    for id in [
      "huckleberryCount", "huckleberryRange", "huckleberryKinds", "huckleberrySkipped",
      "huckleberryConfirm",
    ] {
      let target = element(id, in: app)
      XCTAssertTrue(target.waitForExistence(timeout: 10), id)
      XCTAssertTrue(target.isHittable && scroll.frame.contains(target.frame), id)
    }
    XCTAssertEqual(element("huckleberryCount", in: app).label, "2 entries to import")
    XCTAssertTrue(app.buttons["huckleberryCancel"].isHittable)
    add(
      try capture(
        app, scroll: scroll, named: "backup-\(palette.rawValue)-huckleberry", palette: palette))
  }

  private enum Screen: String { case export, restore }

  @MainActor
  private func captureBackup(_ screen: Screen, palette: Palette) throws {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaBackupFixture", "YES", "-AppleLocale", "en_US",
        "-bottleVolumeUnit", "milliliters", "-growthUnits", "metric",
      ])
    let diaper = app.buttons["logDiaper"]
    XCTAssertTrue(diaper.waitForExistence(timeout: 10))
    diaper.tap()
    app.buttons["Dirty"].tap()
    // The 4 s banner can dismiss before a slow simulator's first query (#398 run 50202990888). The fixture holds only
    // a wet diaper, so a dirty last-diaper row proves this save.
    assertSavedRow("lastDiaper", prefix: "Diaper, dirty", in: app)
    openSettingsAction(screen == .export ? "settingsExport" : "settingsRestore", in: app)
    let scroll = app.scrollViews.containing(.staticText, identifier: "backupCount").firstMatch
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    let viewport = scroll.frame.intersection(app.frame)
    let required: [String]
    switch screen {
    case .export:
      required = [
        "backupCount", "backupRange", "backupExportNotice", "backupShare",
      ]
    case .restore:
      required = [
        "backupCount", "backupRange", "backupMergeNotice", "backupConfirm",
      ]
    }
    XCTAssertTrue(app.buttons["backupCancel"].isHittable)
    for id in required {
      let target = element(id, in: app)
      XCTAssertTrue(target.waitForExistence(timeout: 10), id)
      XCTAssertTrue(
        target.isHittable && !target.frame.isEmpty && viewport.contains(target.frame), id)
    }
    XCTAssertEqual(
      element("backupCount", in: app).label, screen == .export ? "1 event" : "2 events")
    let range = element("backupRange", in: app).label
    XCTAssertFalse(range.isEmpty)
    if screen == .restore { XCTAssertTrue(range.contains(" to "), "Missing date range") }
    let shot = try capture(
      app, scroll: scroll,
      named: "backup-\(palette.rawValue)-\(screen.rawValue)",
      palette: palette)
    if assertCancelDismissesBackup(in: app) { add(shot) }
  }

  @MainActor
  private func assertCancelDismissesBackup(in app: XCUIApplication) -> Bool {
    let cancel = app.buttons.matching(identifier: "backupCancel")
    XCTAssertEqual(cancel.count, 1)
    XCTAssertEqual(cancel.firstMatch.label, "Cancel")
    XCTAssertFalse(app.buttons["backupDone"].exists)
    cancel.firstMatch.tap()
    let dismissed = app.buttons["settingsDone"].wait(for: \.isHittable, toEqual: true, timeout: 10)
    XCTAssertTrue(dismissed, "Cancel did not return to Settings")
    return dismissed
  }

  @MainActor
  private func openSettingsAction(_ id: String, in app: XCUIApplication) {
    app.buttons["settings"].tap()
    let scroll = app.scrollViews["settingsScroll"]
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    let action = app.buttons[id]
    for _ in 0..<4 where !action.isHittable { scroll.swipeUp() }
    XCTAssertTrue(action.isHittable)
    action.tap()
  }
}
