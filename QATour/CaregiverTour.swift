import XCTest

extension QATourTests {
  @MainActor
  func caregivers(at mode: Mode) {
    realJournalSharing(at: mode)
    sharingStatus(at: mode)
    syncOutage(at: mode)
    if mode != .ax5 { sharingExits(at: mode) }
    switch mode {
    case .light:
      ownerInvite(mode: mode)
      sameAccount(mode)
      joinInvite(mode: mode, archive: false)
      interruptedUpgrade(mode)
    case .dark:
      ownerInvite(mode: mode)
      joinInvite(mode: mode, archive: true)
    case .ax5:
      ownerInvite(mode: mode)
      scanAgain(mode)
    }
  }

  @MainActor
  private func sharingStatus(at mode: Mode) {
    launchCaregivers(mode, role: "owner", extra: ["-qaSharingStatus", "synced"])
    var spoken: String?
    if mode != .ax5 { caregiverHome() }
    step("caregiver-sharing-status", flow: "caregivers") {
      if mode == .ax5 { openCaregivers() }
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      let status = app.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value BEGINSWITH %@", "Shared with Sage · Synced"))
        .firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: 10))
      if !status.isHittable { app.scrollViews.firstMatch.swipeDown() }
      XCTAssertTrue(status.isHittable)
      XCTAssertEqual(status.label, "Sync status")
      spoken = try XCTUnwrap(status.value as? String)
      XCTAssertTrue(spoken?.contains("Last synced") == true)
    }
    step("caregiver-settings-status", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      let link = app.buttons["settingsCaregivers"]
      XCTAssertTrue(link.waitForExistence(timeout: 10))
      if !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
      XCTAssertTrue(link.isHittable)
      XCTAssertEqual(link.value as? String, spoken)
      XCTAssertEqual(app.buttons["settingsAccount"].value as? String, "Signed in with Apple")
    }
    step("caregiver-about-status", flow: "caregivers") {
      let sync = element("diagnosticsSync")
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<12 where !sync.isHittable { scroll.swipeUp() }
      XCTAssertTrue(sync.isHittable)
      XCTAssertEqual(sync.value as? String, "Synced")
    }
    switchOff(owner: true)
    if mode == .light { deleteEndedLog() }
  }

  @MainActor
  private func caregiverHome() {
    step("caregiver-home", flow: "caregivers") {
      openCaregivers()
      XCTAssertTrue(app.buttons["caregiverCreate"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["caregiverJoin"].isHittable)
    }
  }

  @MainActor
  private func syncOutage(at mode: Mode) {
    let saves = mode == .light
    let failed = app.buttons.matching(identifier: "caregiverSyncStatus")
      .matching(NSPredicate(format: "value BEGINSWITH %@", "Just you · Couldn’t sync")).firstMatch
    launchCaregivers(mode, role: "owner", extra: ["-qaSyncOutage", "YES"])
    step("caregiver-sync-outage", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(failed.waitForExistence(timeout: 15))
      press(failed)
      let clock = element("caregiverClockWarning")
      XCTAssertTrue(clock.waitForExistence(timeout: 5))
      XCTAssertEqual(
        clock.label, "This iPhone’s clock may be off. Check Date & Time in Settings.")
      XCTAssertTrue(app.buttons["caregiverRetrySync"].exists)
    }
    if saves {
      step("caregiver-sync-offline-save", flow: "caregivers") {
        press(app.navigationBars["Sync status"].buttons.firstMatch)
        press(app.navigationBars["Caregivers"].buttons.firstMatch)
        press(app.buttons["settingsDone"])
        press(app.buttons["logDiaper"])
        press(app.buttons["Wet"])
        assertSaved("Wet diaper saved")
        openCaregivers()
        XCTAssertTrue(failed.waitForExistence(timeout: 5))
        XCTAssertTrue((failed.value as? String)?.contains("1 entry waiting") == true)
      }
    }
    step("caregiver-sync-diagnostics", flow: "caregivers") {
      if saves { press(failed) }
      press(app.buttons["caregiverSyncDiagnostics"])
      let paused = element("caregiverServerWarning")
      XCTAssertTrue(paused.waitForExistence(timeout: 5))
      XCTAssertEqual(paused.label, "Sync server not responding (it may be paused)")
      XCTAssertEqual(element("Pending entries").value as? String, saves ? "1" : "0")
    }
    step("caregiver-sync-retry", flow: "caregivers") {
      press(app.navigationBars["Diagnostics"].buttons.firstMatch)
      press(app.buttons["caregiverRetrySync"])
      let synced = app.descendants(matching: .any).matching(identifier: "caregiverSyncState")
        .matching(NSPredicate(format: "value BEGINSWITH %@", "Just you · Synced")).firstMatch
      XCTAssertTrue(synced.waitForExistence(timeout: 15))
      XCTAssertFalse(app.buttons["caregiverRetrySync"].exists)
      XCTAssertFalse(element("caregiverClockWarning").exists)
    }
  }

  @MainActor
  private func interruptedUpgrade(_ mode: Mode) {
    let journal = UUID()
    launchCaregivers(mode, role: "owner", journal: journal, extra: ["-qaUpgradeFailure", "YES"])
    step("caregiver-upgrade-failed", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      let error = element("caregiverError")
      XCTAssertTrue(error.waitForExistence(timeout: 5))
      XCTAssertEqual(
        error.label, "Couldn’t verify the journal update. Sharing hasn’t started. Try again.")
      XCTAssertFalse(app.buttons["caregiverInvite"].exists)
    }
    launchCaregivers(mode, role: "owner", journal: journal)
    step("caregiver-upgrade-retried", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverOwner").waitForExistence(timeout: 5))
    }
  }
}

extension QATourTests {
  @MainActor
  func launchCaregivers(
    _ mode: Mode, role: String, journal: UUID = UUID(), signedOut: Bool = false,
    extra: [String] = []
  ) {
    launch(
      mode,
      arguments: [
        "-qaJournal", journal.uuidString, "-qaCaregivers", role,
        signedOut ? "--fake-account-signed-out" : "--fake-account-signed-in",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
  }

  @MainActor
  func openCaregivers() {
    press(app.buttons["settings"])
    pressSettingsRow("settingsCaregivers")
    XCTAssertTrue(app.navigationBars["Caregivers"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func sameAccount(_ mode: Mode) {
    launchCaregivers(
      mode, role: "join", extra: ["-qaSameAccount", "YES", "-qaLeftoverPractice", "YES"])
    deletePracticeLog()
    step("caregiver-same-account", flow: "caregivers") {
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      let submit = app.buttons["caregiverSubmit"]
      XCTAssertTrue(submit.waitForExistence(timeout: 5))
      XCTAssertEqual(submit.label, "Join as Sage")
      XCTAssertFalse(app.textFields["caregiverName"].exists)
      press(submit)
      XCTAssertTrue(app.buttons["caregiverAdd"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
    }
  }

  // Practice sharing is gone. Its log stays on the server until the owner deletes it here.
  @MainActor
  private func deletePracticeLog() {
    let delete = app.buttons["caregiverDeletePractice"]
    let dialog = app.alerts["Delete practice log?"]
    step("caregiver-delete-practice-dialog", flow: "caregivers") {
      openCaregivers()
      XCTAssertTrue(delete.waitForExistence(timeout: 10))
      XCTAssertEqual(delete.label, "Delete practice log")
      XCTAssertFalse(app.buttons["caregiverSyncStatus"].exists)
      press(delete)
      XCTAssertTrue(dialog.waitForExistence(timeout: 5))
    }
    step("caregiver-delete-practice-result", flow: "caregivers") {
      press(dialog.buttons["Delete"])
      XCTAssertTrue(delete.waitForNonExistence(timeout: 10))
      XCTAssertTrue(app.buttons["caregiverJoin"].exists)
    }
  }

  @MainActor
  private func joinInvite(mode: Mode, archive: Bool) {
    let journal = UUID()
    let fixture = [archive ? "-qaInterruptFetch" : "-qaJoinConflict", "YES"]
    launchCaregivers(mode, role: "join", journal: journal, signedOut: true, extra: fixture)
    step("caregiver-choice", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      press(element("accountSignIn"))
      XCTAssertTrue(app.textFields["caregiverName"].waitForExistence(timeout: 5))
      let submit = app.buttons["caregiverSubmit"]
      XCTAssertEqual(submit.label, "Join log")
      XCTAssertFalse(element("caregiverMemberPeer").exists)
      press(submit)
      requireJoinChoice()
    }
    if archive { interruptArchive(mode, journal: journal) }
    finishJoin(archive: archive)
  }

  @MainActor
  func requireJoinChoice(count: Int = 132) {
    requireJoinSummary(count: count)
    let add = app.buttons["caregiverAdd"]
    let archive = app.buttons["caregiverArchive"]
    XCTAssertEqual(add.label, "Add to the log")
    XCTAssertEqual(
      add.value as? String,
      """
      Share with your partner. This may include entries and notes from earlier shared logs. \
      Entries you already removed stay on this iPhone.
      """)
    XCTAssertEqual(archive.label, "Archive on this iPhone")
    XCTAssertEqual(
      archive.value as? String, "Keep for export only. These won’t appear in the timeline.")
    XCTAssertLessThan(element("caregiverSummary").frame.minY, add.frame.minY)
    XCTAssertLessThan(add.frame.minY, archive.frame.minY)
    XCTAssertFalse(app.buttons["caregiverResume"].exists)
  }

  @MainActor
  private func requireJoinSummary(count: Int) {
    let summary = element("caregiverSummary")
    XCTAssertTrue(summary.waitForExistence(timeout: 10))
    XCTAssertEqual(summary.label, "\(count) entries · Jan 3 to Jan 5")
    let status = element("caregiverSharingStatus").value as? String
    XCTAssertTrue(status?.contains("You joined. Sync hasn’t started.") == true)
    XCTAssertFalse(status?.contains("Last synced") == true)
    XCTAssertFalse(app.buttons["erase-phone"].exists)
  }

  @MainActor
  private func interruptArchive(_ mode: Mode, journal: UUID) {
    step("caregiver-archive-interrupted", flow: "caregivers") {
      press(app.buttons["caregiverArchive"])
      XCTAssertTrue(element("caregiverError").waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["caregiverResume"].exists)
      XCTAssertFalse(element("caregiverJoined").exists)
    }
    launchCaregivers(mode, role: "join", journal: journal)
    step("caregiver-archive-relaunch", flow: "caregivers") {
      openCaregivers()
      let choice = element("caregiverResumeChoice")
      XCTAssertTrue(choice.waitForExistence(timeout: 5))
      requireJoinSummary(count: 132)
      XCTAssertEqual(choice.label, "Archive on this iPhone")
      XCTAssertEqual(app.buttons["caregiverResume"].label, "Continue")
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      XCTAssertFalse(app.buttons["caregiverArchive"].exists)
    }
  }

  @MainActor
  private func finishJoin(archive: Bool) {
    step(archive ? "caregiver-archived" : "caregiver-added", flow: "caregivers") {
      press(app.buttons[archive ? "caregiverResume" : "caregiverAdd"])
      XCTAssertTrue(element("caregiverJoined").waitForExistence(timeout: 10))
      if !archive {
        XCTAssertEqual(
          element("caregiverConflicts").label,
          "1 conflict. This iPhone kept the entry it already had.")
      }
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
    }
    step("caregiver-partner-members", flow: "caregivers") {
      let partner = element("caregiverMemberSelf")
      XCTAssertTrue(partner.waitForExistence(timeout: 5))
      XCTAssertEqual(partner.label, "Partner (You), Partner")
      XCTAssertEqual(element("caregiverMemberPeer").label, "Owner, Owner")
      XCTAssertFalse(app.buttons["caregiverRemove"].exists)
      XCTAssertTrue(app.buttons["caregiverLeave"].exists)
    }
    if archive { archivePreview() }
  }

  @MainActor
  private func archivePreview() {
    step("caregiver-archive-export", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      pressSettingsRow("settingsExport")
      press(app.buttons["backupArchivedEntries"])
      XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: 5))
      XCTAssertEqual(element("backupCount").label, "132 events")
      for day in ["Jan 3", "Jan 5"] {
        XCTAssertTrue(element("backupRange").label.contains(day))
      }
    }
  }
}
