import XCTest

extension QATourTests {
  @MainActor
  func realJournalSharing(at mode: Mode) {
    launchCaregivers(mode, role: "join", extra: ["-qaRealSync", "YES"])
    step("caregiver-real-choice", flow: "caregivers") {
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
      openCaregivers()
      for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
        press(app.buttons[id])
      }
      let summary = element("caregiverSummary")
      XCTAssertTrue(summary.waitForExistence(timeout: 10))
      XCTAssertTrue(summary.label.hasPrefix("1 entry · "))
      let status = element("caregiverSharingStatus")
      XCTAssertTrue((status.value as? String)?.contains("Finish setup") == true)
      let add = app.buttons["caregiverAdd"]
      XCTAssertTrue((add.value as? String)?.contains("already removed") == true)
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
      XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
    }
    step("caregiver-real-joined", flow: "caregivers") {
      press(app.buttons[mode == .dark ? "caregiverArchive" : "caregiverAdd"])
      let status = app.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value BEGINSWITH %@", "Shared with Owner · Synced"))
        .firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: 15))
      XCTAssertEqual(element("caregiverMemberSelf").label, "Partner (You), Partner")
      XCTAssertEqual(element("caregiverMemberPeer").label, "Owner, Owner")
      XCTAssertFalse(app.buttons["caregiverPracticeJournal"].exists)
      XCTAssertFalse(element("caregiverPracticeCount").exists)
      XCTAssertTrue(app.buttons["caregiverLeave"].exists)
    }
    step("caregiver-real-leave", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      let toggle = app.switches["settingsSyncSwitch"]
      XCTAssertTrue(toggle.waitForExistence(timeout: 5))
      XCTAssertEqual(toggle.label, "Sync with caregivers")
      XCTAssertEqual(toggle.value as? String, "1")
      press(toggle)
      press(app.alerts.buttons["Leave"])
      let ended = app.buttons.matching(identifier: "settingsCaregivers")
        .matching(NSPredicate(format: "value BEGINSWITH %@", "Sharing ended · Off")).firstMatch
      XCTAssertTrue(ended.waitForExistence(timeout: 10))
      XCTAssertEqual(toggle.value as? String, "0")
    }
  }
}
