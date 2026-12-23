import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testRealJournalSharingLight() throws {
    try captureRealSharing(.light)
  }

  @MainActor
  func testRealJournalSharingDark() throws {
    try captureRealSharing(.dark)
  }

  @MainActor
  private func captureRealSharing(_ palette: Palette) throws {
    let prefix = "caregiver-real-\(palette.rawValue)"
    let flags = ["-qaRealSync", "YES"]
    try captureRealHealth(palette, prefix: prefix)

    let owner = try openCaregivers(palette, role: "owner", extra: flags)
    tapWhenEnabled(owner.buttons["caregiverCreate"])
    let disclosure = element("caregiverUpload", in: owner)
    XCTAssertTrue(disclosure.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(disclosure.label.contains("already removed"))
    let submit = owner.buttons["caregiverSubmit"]
    add(try captureRow(submit, in: owner, name: "\(prefix)-create", palette: palette))
    tapWhenEnabled(submit)
    for id in ["caregiverInvite", "caregiverShowCode"] {
      tapWhenEnabled(owner.buttons[id])
    }
    let status = owner.buttons.matching(identifier: "caregiverSyncStatus")
      .matching(NSPredicate(format: "value BEGINSWITH %@", "Shared with Partner · Synced"))
      .firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(owner.buttons["caregiverPracticeJournal"].exists)
    waitForLabel(element("caregiverMemberSelf", in: owner), "Caregiver (You), Owner", in: owner)
    waitForLabel(element("caregiverMemberPeer", in: owner), "Partner, Partner", in: owner)
    add(try captureRow(status, in: owner, name: "\(prefix)-members", palette: palette))
    tapWhenEnabled(status)
    let diagnostics = owner.buttons["caregiverSyncDiagnostics"]
    XCTAssertTrue(diagnostics.waitForExistence(timeout: Self.busyTimeout))
    add(try captureRow(diagnostics, in: owner, name: "\(prefix)-health", palette: palette))
    tapWhenEnabled(owner.navigationBars["Sync status"].buttons.firstMatch)
    try captureRealEnd(owner, palette: palette, prefix: prefix)
  }

  @MainActor
  private func captureRealHealth(_ palette: Palette, prefix: String) throws {
    let states = [
      ("waiting", "Shared with Owner · 2 entries waiting"),
      ("offline", "Last shared with Owner · Offline"),
      ("failed", "Shared with Owner · Couldn’t sync"),
    ]
    for (state, expected) in states {
      let guest = try openCaregivers(
        palette, role: "join",
        extra: ["-qaRealSync", "YES", "-qaRealSyncHistory", "YES", "-qaSharingStatus", state])
      defer { guest.terminate() }
      for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
        tapWhenEnabled(guest.buttons[id])
      }
      if state == "waiting" {
        waitForLabel(
          element("caregiverSummary", in: guest), "2 entries · Jan 3 to Jan 5", in: guest)
        XCTAssertFalse(guest.buttons["caregiverSyncStatus"].exists)
        add(
          try captureRow(
            guest.buttons["caregiverArchive"], in: guest, name: "\(prefix)-choice", palette: palette
          ))
      }
      tapWhenEnabled(guest.buttons["caregiverAdd"])
      let status = guest.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value BEGINSWITH %@", expected)).firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: Self.busyTimeout), expected)
      XCTAssertEqual(status.label, "Sync status")
      let value = try XCTUnwrap(status.value as? String)
      XCTAssertTrue(value.contains("Last synced: Jan 4, 2026"))
      XCTAssertTrue(value.contains("2 entries waiting"))
      XCTAssertTrue(value.contains("2 entries only on this iPhone"))

      tapWhenEnabled(status)
      let summary = element("caregiverSyncState", in: guest)
      waitForLabel(summary, "Sync status", in: guest)
      XCTAssertEqual(summary.value as? String, value)
      XCTAssertEqual(guest.buttons["caregiverRetrySync"].exists, state != "waiting")
      add(try captureRow(summary, in: guest, name: "\(prefix)-\(state)", palette: palette))
      if state == "waiting" {
        tapWhenEnabled(guest.buttons["caregiverSyncDiagnostics"])
        let localOnly = element("Only on this iPhone", in: guest)
        XCTAssertTrue(localOnly.waitForExistence(timeout: Self.busyTimeout))
        XCTAssertEqual(localOnly.value as? String, "2")
        add(try captureRow(localOnly, in: guest, name: "\(prefix)-local-only", palette: palette))
      }
    }
  }

  @MainActor
  private func captureRealEnd(_ app: XCUIApplication, palette: Palette, prefix: String) throws {
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = app.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync with caregivers", in: app)
    XCTAssertEqual(toggle.value as? String, "1")
    XCTAssertTrue(toggle.isEnabled)
    add(try captureRow(toggle, in: app, name: "\(prefix)-settings", palette: palette))
    tapWhenEnabled(toggle)
    let end = app.buttons["confirmEndSharing"]
    add(captureConfirmation(app, action: end, name: "\(prefix)-end"))
    tapWhenEnabled(end)
    let off = app.switches.matching(identifier: "settingsSyncSwitch")
      .matching(NSPredicate(format: "value == %@", "0")).firstMatch
    XCTAssertTrue(off.waitForExistence(timeout: Self.busyTimeout))
    tapWhenEnabled(app.buttons["settingsCaregivers"])
    XCTAssertTrue(element("caregiverSharingEnded", in: app).waitForExistence(timeout: 10))
    XCTAssertFalse(element("caregiverMemberPeer", in: app).exists)
    XCTAssertTrue(app.buttons["caregiverDeleteEnded"].waitForExistence(timeout: 10))
    app.terminate()
  }
}
