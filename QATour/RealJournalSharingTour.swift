import XCTest

extension QATourTests {
  @MainActor
  func realJournalSharing(at mode: Mode) {
    let history = ["-qaRealSync", "YES", "-qaRealSyncHistory", "YES"]
    launchCaregivers(mode, role: "join", extra: history)
    step("caregiver-real-choice", flow: "caregivers") {
      openRealHistoryChoice()
      let summary = element("caregiverSummary")
      XCTAssertTrue(summary.waitForExistence(timeout: 10))
      XCTAssertEqual(summary.label, "2 entries · Jan 3 to Jan 5")
      let status = element("caregiverSharingStatus")
      XCTAssertTrue((status.value as? String)?.contains("Finish setup") == true)
      let add = app.buttons["caregiverAdd"]
      XCTAssertTrue((add.value as? String)?.contains("already removed") == true)
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
      XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
      revealRealSharingRow(summary)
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

    realSharingHealth(at: mode, history: history)
  }

  @MainActor
  private func realSharingHealth(at mode: Mode, history: [String]) {
    let states = [
      ("waiting", "Shared with Owner · 2 entries waiting"),
      ("offline", "Last shared with Owner · Offline"),
      ("failed", "Shared with Owner · Couldn’t sync"),
    ]
    for (state, expected) in states {
      launchCaregivers(mode, role: "join", extra: history + ["-qaSharingStatus", state])
      step("caregiver-real-\(state)", flow: "caregivers") {
        openRealHistoryChoice()
        press(app.buttons["caregiverAdd"])
        let link = app.buttons.matching(identifier: "caregiverSyncStatus")
          .matching(NSPredicate(format: "value BEGINSWITH %@", expected)).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15), expected)
        XCTAssertEqual(link.label, "Sync status")
        let value = try XCTUnwrap(link.value as? String)
        XCTAssertTrue(value.contains("Last synced: Jan 4, 2026"))
        XCTAssertTrue(value.contains("2 entries waiting"))
        XCTAssertTrue(value.contains("2 entries only on this iPhone"))
        press(link)
        let summary = element("caregiverSyncState")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(summary.label, "Sync status")
        XCTAssertEqual(summary.value as? String, value)
        XCTAssertEqual(app.buttons["caregiverRetrySync"].exists, state != "waiting")
        revealRealSharingRow(summary)
      }
      if state == "waiting" {
        step("caregiver-real-local-only", flow: "caregivers") {
          press(app.buttons["caregiverSyncDiagnostics"])
          let localOnly = element("Only on this iPhone")
          XCTAssertTrue(localOnly.waitForExistence(timeout: 10))
          XCTAssertEqual(localOnly.value as? String, "2")
          revealRealSharingRow(localOnly)
        }
      }
    }
  }

  @MainActor
  private func openRealHistoryChoice() {
    openCaregivers()
    for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
      press(app.buttons[id])
    }
  }

  @MainActor
  private func revealRealSharingRow(_ row: XCUIElement) {
    let scroll = app.scrollViews.firstMatch
    let viewport = scroll.frame.intersection(app.frame)
    let top = max(viewport.minY, app.navigationBars.firstMatch.frame.maxY)
    for _ in 0..<4 where row.frame.minY < top { drag(scroll, from: 0.3, to: 0.55) }
    for _ in 0..<4 where row.frame.maxY > viewport.maxY { drag(scroll, from: 0.7, to: 0.45) }
    XCTAssertGreaterThanOrEqual(row.frame.minY, top)
    XCTAssertLessThanOrEqual(row.frame.maxY, viewport.maxY)
  }
}
