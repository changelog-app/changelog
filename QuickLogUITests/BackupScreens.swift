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
    assertSaved("Dirty diaper saved on this iPhone", in: app)
    app.buttons["backupSettings"].tap()
    let action = app.buttons[screen == .export ? "backupExport" : "backupImport"]
    XCTAssertTrue(action.waitForExistence(timeout: 10))
    action.tap()

    let scroll = app.scrollViews.containing(.button, identifier: "backupCancel").firstMatch
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    let viewport = scroll.frame.intersection(app.frame)
    let required: [String]
    switch screen {
    case .export:
      required = [
        "backupCount", "backupRange", "backupExportNotice", "backupShare", "backupCancel",
      ]
    case .restore:
      required = [
        "backupCount", "backupRange", "backupMergeNotice", "backupConfirm", "backupCancel",
      ]
    }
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
    add(shot)
  }
}
