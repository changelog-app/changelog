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
    if mode != .ax5 { caregiverHome() }
    step("caregiver-sharing-status", flow: "caregivers") {
      if mode == .ax5 { openCaregivers() }
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      requireHealthyCaregivers("Shared with Sage")
    }
    step("caregiver-settings-status", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      let link = app.buttons["settingsCaregivers"]
      XCTAssertTrue(link.waitForExistence(timeout: 10))
      if !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
      XCTAssertTrue(link.isHittable)
      XCTAssertEqual(link.value as? String, "Shared with Sage")
      XCTAssertEqual(app.buttons["settingsAccount"].value as? String, "Signed in with Apple")
    }
    step("caregiver-sync-online-today", flow: "caregivers") {
      press(app.buttons["settingsDone"])
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
      XCTAssertFalse(app.buttons["offlineSync"].exists)
    }
    step("caregiver-sync-online-timeline", flow: "caregivers") {
      press(app.tabBars.buttons["Timeline"])
      XCTAssertTrue(element("timelineRow").waitForExistence(timeout: 10))
      XCTAssertFalse(app.buttons["offlineSync"].exists)
      XCTAssertFalse(unsentTimelineRows.firstMatch.exists)
    }
    step("caregiver-about-status", flow: "caregivers") {
      press(app.tabBars.buttons["Today"])
      press(app.buttons["settings"])
      let copy = app.buttons["copyDiagnostics"]
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<12 where !copy.isHittable { scroll.swipeUp() }
      XCTAssertTrue(copy.isHittable)
      XCTAssertFalse(element("diagnosticsSync").exists)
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
    let failed = app.buttons.matching(identifier: "caregiverSyncStatus")
      .matching(NSPredicate(format: "value BEGINSWITH %@", "Just you · Couldn’t sync")).firstMatch
    launchCaregivers(mode, role: "owner", extra: ["-qaSyncOutage", "YES"])
    step("caregiver-sync-outage", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(failed.waitForExistence(timeout: 15))
      press(failed)
      let status = element("caregiverSyncState")
      XCTAssertTrue(status.waitForExistence(timeout: 5))
      XCTAssertTrue((status.value as? String)?.contains("Couldn’t sync") == true)
      XCTAssertTrue(app.buttons["caregiverRetrySync"].exists)
    }
    step("caregiver-sync-offline-save", flow: "caregivers") {
      press(app.navigationBars["Sync status"].buttons.firstMatch)
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      press(app.buttons["settingsDone"])
      requireOfflineSyncIcon()
      press(app.buttons["logDiaper"])
      press(app.buttons["Wet"])
      assertSaved("Wet diaper saved")
    }
    step("caregiver-sync-offline-timeline", flow: "caregivers") {
      press(app.tabBars.buttons["Timeline"])
      requireOfflineSyncIcon()
      let unsent = unsentTimelineRows.firstMatch
      let scroll = app.scrollViews.firstMatch
      for _ in 0..<4 where !element("timelineRow").isHittable { scroll.swipeUp() }
      XCTAssertTrue(unsent.waitForExistence(timeout: 15))
      XCTAssertTrue(unsent.isHittable)
    }
    syncOutageDetails(failed)
    syncOutageRecovery(at: mode)
  }

  @MainActor
  private func syncOutageDetails(_ failed: XCUIElement) {
    step("caregiver-sync-offline-caregivers", flow: "caregivers") {
      press(app.buttons["offlineSync"])
      XCTAssertTrue(app.navigationBars["Caregivers"].waitForExistence(timeout: 10))
      XCTAssertTrue(failed.waitForExistence(timeout: 5))
      XCTAssertTrue((failed.value as? String)?.contains("1 entry waiting") == true)
      XCTAssertTrue(failed.isHittable)
    }
    step("caregiver-sync-offline-settings", flow: "caregivers") {
      press(app.navigationBars["Caregivers"].buttons.firstMatch)
      press(app.tabBars.buttons["Today"])
      press(app.buttons["settings"])
      let settings = app.buttons["settingsCaregivers"]
      let scroll = app.scrollViews["settingsScroll"]
      for _ in 0..<4 where !settings.isHittable { scroll.swipeUp() }
      XCTAssertTrue(settings.isHittable)
      let value = try XCTUnwrap(settings.value as? String)
      XCTAssertTrue(value.contains("Couldn’t sync"))
      XCTAssertTrue(value.contains("1 entry waiting"))
      XCTAssertTrue(value.contains("Last synced: Never"))
      XCTAssertTrue(app.buttons["caregiverRetrySync"].exists)
    }
    step("caregiver-sync-diagnostics", flow: "caregivers") {
      pressSettingsRow("settingsCaregivers")
      press(failed)
      press(app.buttons["caregiverSyncDiagnostics"])
      let paused = element("caregiverServerWarning")
      XCTAssertTrue(paused.waitForExistence(timeout: 5))
      XCTAssertEqual(paused.label, "Sync server not responding (it may be paused)")
      XCTAssertEqual(element("Pending entries").value as? String, "1")
    }
  }

  @MainActor
  private func syncOutageRecovery(at mode: Mode) {
    step("caregiver-sync-retry", flow: "caregivers") {
      press(app.navigationBars["Diagnostics"].buttons.firstMatch)
      press(app.buttons["caregiverRetrySync"])
      XCTAssertTrue(app.buttons["caregiverRetrySync"].waitForNonExistence(timeout: 15))
      XCTAssertEqual(element("caregiverSyncState").label, "Just you")
      requireHealthySyncDiagnostics()
      press(app.navigationBars["Sync status"].buttons.firstMatch)
      requireHealthyCaregivers("Just you")
    }
    if mode == .light {
      step("caregiver-sync-delivered", flow: "caregivers") {
        press(app.navigationBars["Caregivers"].buttons.firstMatch)
        press(app.buttons["settingsDone"])
        XCTAssertTrue(app.buttons["offlineSync"].waitForNonExistence(timeout: 10))
        press(app.tabBars.buttons["Timeline"])
        XCTAssertTrue(element("timelineRow").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["offlineSync"].exists)
        XCTAssertFalse(unsentTimelineRows.firstMatch.exists)
      }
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
  private func requireOfflineSyncIcon() {
    let icons = app.buttons.matching(identifier: "offlineSync")
    let icon = icons.firstMatch
    XCTAssertTrue(icon.waitForExistence(timeout: 10))
    XCTAssertEqual(icons.count, 1)
    XCTAssertEqual(icon.label, "Offline, newer entries may be missing")
    XCTAssertTrue(icon.isHittable)
    XCTAssertGreaterThanOrEqual(icon.frame.width, 44)
    XCTAssertGreaterThanOrEqual(icon.frame.height, 44)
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
