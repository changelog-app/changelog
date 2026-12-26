import XCTest

extension QATourTests {
  @MainActor
  func requireHealthyCaregivers(_ relationship: String) {
    let row = app.descendants(matching: .any).matching(identifier: "caregiverSharingStatus")
      .matching(NSPredicate(format: "label == %@", relationship)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 15))
    let scroll = app.scrollViews.firstMatch
    for _ in 0..<4 where !row.isHittable { scroll.swipeDown() }
    XCTAssertTrue(row.isHittable)
    XCTAssertTrue((row.value as? String ?? "").isEmpty)
    XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
    XCTAssertFalse(app.buttons["caregiverRetrySync"].exists)
  }

  @MainActor
  var unsentTimelineRows: XCUIElementQuery {
    app.buttons.matching(identifier: "timelineRow")
      .matching(NSPredicate(format: "value CONTAINS %@", "Not synced yet"))
  }

  @MainActor
  func requireHealthySyncDiagnostics() {
    press(app.buttons["caregiverSyncDiagnostics"])
    let lastSync = element("Last sync")
    XCTAssertTrue(lastSync.waitForExistence(timeout: 10))
    XCTAssertFalse((lastSync.value as? String ?? "").isEmpty)
    XCTAssertNotEqual(lastSync.value as? String, "Never")
    XCTAssertFalse(app.staticTexts["Synced"].exists)
    XCTAssertFalse(app.staticTexts["All entries synced"].exists)
    press(app.navigationBars["Diagnostics"].buttons.firstMatch)
  }

  @MainActor
  func realJournalSharing(at mode: Mode) {
    let history = ["-qaRealSyncHistory", "YES"]
    launchCaregivers(mode, role: "join", extra: history)
    step("caregiver-real-choice", flow: "caregivers") {
      openRealHistoryChoice()
      let summary = element("caregiverSummary")
      XCTAssertTrue(summary.waitForExistence(timeout: 10))
      XCTAssertEqual(summary.label, "2 entries · Jan 3 to Jan 5")
      let status = element("caregiverSharingStatus")
      XCTAssertTrue((status.value as? String)?.contains("Finish setup") == true)
      let add = app.buttons["caregiverAdd"]
      XCTAssertEqual(
        add.value as? String,
        """
        Share with your partner. This may include entries and notes from earlier shared logs. \
        Entries you already removed stay on this iPhone.
        """)
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
      XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
      revealRealSharingRow(summary)
    }
    step("caregiver-real-joined", flow: "caregivers") {
      press(app.buttons[mode == .dark ? "caregiverArchive" : "caregiverAdd"])
      requireHealthyCaregivers("Shared with Owner")
      XCTAssertEqual(element("caregiverMemberSelf").label, "Partner (You), Partner")
      XCTAssertEqual(element("caregiverMemberPeer").label, "Owner, Owner")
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
        .matching(NSPredicate(format: "value == %@", "Sharing ended")).firstMatch
      XCTAssertTrue(ended.waitForExistence(timeout: 10))
      XCTAssertEqual(toggle.value as? String, "0")
    }

    realSharingHealth(at: mode, history: history)
  }

  @MainActor
  private func realSharingHealth(at mode: Mode, history: [String]) {
    let states = [
      ("waiting", "Shared with Owner · Waiting to sync"),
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
        press(link)
        let summary = element("caregiverSyncState")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(summary.label, "Sharing status")
        XCTAssertEqual(summary.value as? String, value)
        if state != "waiting" { XCTAssertTrue(app.buttons["caregiverRetrySync"].exists) }
        revealRealSharingRow(summary)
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
