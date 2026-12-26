import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testRealJournalSharing() throws {
    try captureRealHealth()

    let owner = try openCaregivers(role: "owner")
    tapWhenEnabled(owner.buttons["caregiverCreate"])
    let disclosure = element("caregiverUpload", in: owner)
    XCTAssertTrue(disclosure.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(disclosure.label.contains("already removed"))
    let submit = owner.buttons["caregiverSubmit"]
    try captureRow(submit, in: owner, name: "caregiver-real-light-create")
    tapWhenEnabled(submit)
    for id in ["caregiverInvite", "caregiverShowCode"] {
      tapWhenEnabled(owner.buttons[id])
    }
    let status = healthySharingRow("Shared with Partner", in: owner)
    waitForLabel(element("caregiverMemberSelf", in: owner), "Caregiver (You), Owner", in: owner)
    waitForLabel(element("caregiverMemberPeer", in: owner), "Partner, Partner", in: owner)
    try captureRow(status, in: owner, name: "caregiver-real-light-members")
    try captureRealEnd(owner)
  }

  @MainActor
  private func captureRealHealth() throws {
    let states = [
      ("waiting", "Shared with Owner · Waiting to sync"),
      ("offline", "Last shared with Owner · Offline"),
      ("failed", "Shared with Owner · Couldn’t sync"),
    ]
    for (state, expected) in states {
      let guest = try openCaregivers(
        role: "join", extra: ["-qaRealSyncHistory", "YES", "-qaSharingStatus", state])
      defer { guest.terminate() }
      for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
        tapWhenEnabled(guest.buttons[id])
      }
      if state == "waiting" {
        waitForLabel(
          element("caregiverSummary", in: guest), "2 entries · Jan 3 to Jan 5", in: guest)
        XCTAssertFalse(guest.buttons["caregiverSyncStatus"].exists)
        let notice = guest.buttons["caregiverAdd"].value as? String
        XCTAssertTrue(notice?.contains("notes from earlier shared logs") == true)
        try captureRow(
          guest.buttons["caregiverArchive"], in: guest, name: "caregiver-real-light-choice")
      }
      tapWhenEnabled(guest.buttons["caregiverAdd"])
      let status = guest.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value BEGINSWITH %@", expected)).firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: Self.busyTimeout), expected)
      XCTAssertEqual(status.label, "Sync status")
      let value = try XCTUnwrap(status.value as? String)
      XCTAssertTrue(value.contains("Last synced: Jan 4, 2026"))
      XCTAssertTrue(value.contains("2 entries waiting"))

      tapWhenEnabled(status)
      let summary = element("caregiverSyncState", in: guest)
      waitForLabel(summary, "Sharing status", in: guest)
      XCTAssertEqual(summary.value as? String, value)
      XCTAssertTrue(guest.buttons["caregiverRetrySync"].exists)
      try captureRow(summary, in: guest, name: "caregiver-real-light-\(state)")
    }
  }

  @MainActor
  private func captureRealEnd(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = app.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync with caregivers", in: app)
    XCTAssertEqual(toggle.value as? String, "1")
    XCTAssertTrue(toggle.isEnabled)
    try captureRow(toggle, in: app, name: "caregiver-real-light-settings")
    tapWhenEnabled(toggle)
    let end = app.buttons["confirmEndSharing"]
    try captureConfirmation(app, action: end, name: "caregiver-real-light-end")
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
