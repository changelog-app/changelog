import XCTest

extension QATourTests {
  @MainActor
  func caregivers(at mode: Mode) {
    sharingStatus(at: mode)
    syncStatus(at: mode)
    if mode != .ax5 { sharingExits(at: mode) }
    switch mode {
    case .light:
      ownerInvite(mode: mode)
      sameAccount(mode)
      joinInvite(mode: mode, archive: false)
      interruptedUpgrade(mode)
    case .dark:
      ownerInvite(mode: mode)
    case .night:
      joinInvite(mode: mode, archive: true)
    case .ax5:
      launchCaregivers(mode, role: "join")
      step("caregiver-start", flow: "caregivers") {
        openCaregivers()
        XCTAssertTrue(app.buttons["caregiverCreate"].exists)
        press(app.buttons["caregiverJoin"])
        XCTAssertTrue(app.buttons["caregiverFakeScan"].waitForExistence(timeout: 5))
      }
    }
  }

  @MainActor
  private func sharingStatus(at mode: Mode) {
    launchCaregivers(mode, role: "owner", extra: ["-qaSharingStatus", "synced"])
    var spoken: String?
    step("caregiver-sharing-status", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      let status = app.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value CONTAINS %@", "Practice · Shared with Sage · Synced"))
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
  private func syncStatus(at mode: Mode) {
    launchCaregivers(
      mode, role: "owner", extra: ["-qaSyncOutage", "YES", "-qaSharingStatus", "failed"])
    let captureHome = mode == .light || mode == .night
    if captureHome { caregiverHome() }
    step("caregiver-sync-outage", flow: "caregivers") {
      if !captureHome { openCaregivers() }
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      press(app.buttons["caregiverSyncStatus"])
      let failed = app.buttons["practiceSyncRetry"]
      XCTAssertTrue(failed.waitForExistence(timeout: 5))
      XCTAssertEqual(failed.label, "Couldn't sync. Tap to retry.")
      XCTAssertEqual(
        element("practiceClockWarning").label,
        "This iPhone's clock may be off. Check Date & Time in Settings.")
      XCTAssertFalse(app.buttons["practiceAddEntry"].exists)
      XCTAssertFalse(element("practiceEntryCount").exists)
    }
    openPracticeJournal(at: mode)
    checkSyncDiagnostics(afterLocalSave: mode == .light)
    if mode == .light {
      practiceFeedTimer()
      emptyPracticeJournal(mode)
    }
  }

  @MainActor
  private func openPracticeJournal(at mode: Mode) {
    step("caregiver-practice-journal", flow: "caregivers") {
      press(app.navigationBars["Sync status"].buttons.firstMatch)
      openPracticeJournal()
      let latest = element("practiceEntryCount")
      XCTAssertTrue(latest.waitForExistence(timeout: 5))
      XCTAssertEqual(latest.value as? String, "2 practice entries")
      XCTAssertTrue(app.buttons["practiceAddEntry"].exists)
    }
    if mode == .light {
      step("caregiver-sync-offline-save", flow: "caregivers") {
        let latest = element("practiceEntryCount")
        let previous = latest.label
        press(app.buttons["practiceAddEntry"])
        XCTAssertTrue(
          app.staticTexts["Wet diaper saved on this iPhone."].waitForExistence(timeout: 5))
        XCTAssertEqual(latest.value as? String, "3 practice entries")
        XCTAssertTrue(latest.label.hasPrefix("Diaper, wet ·"), latest.label)
        XCTAssertNotEqual(latest.label, previous)
        let status = element("practiceJournalSyncStatus").value as? String
        XCTAssertTrue(status?.contains("Couldn’t sync") == true)
      }
    }
  }

  @MainActor
  private func checkSyncDiagnostics(afterLocalSave: Bool) {
    step("caregiver-sync-diagnostics", flow: "caregivers") {
      press(app.navigationBars["Practice journal"].buttons.firstMatch)
      press(app.buttons["caregiverSyncStatus"])
      press(app.buttons["practiceSyncDiagnostics"])
      let paused = element("practiceServerWarning")
      XCTAssertTrue(paused.waitForExistence(timeout: 5))
      XCTAssertEqual(paused.label, "Sync server not responding (it may be paused)")
      let pending = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label == %@ AND value == %@", "Pending entries", afterLocalSave ? "3" : "2")
      ).firstMatch
      XCTAssertTrue(pending.waitForExistence(timeout: 5))
      XCTAssertFalse(element("practiceEntryCount").exists)
    }
    step("caregiver-sync-retry", flow: "caregivers") {
      press(app.navigationBars["Diagnostics"].buttons.element(boundBy: 0))
      press(app.buttons["practiceSyncRetry"])
      let synced = element("practiceSyncState")
      XCTAssertTrue(synced.waitForExistence(timeout: 5))
      XCTAssertEqual(synced.label, "Synced")
      XCTAssertFalse(element("practiceClockWarning").exists)
    }
  }

  @MainActor
  private func practiceFeedTimer() {
    let start = app.buttons["Start practice feed"]
    let stop = app.buttons["Stop practice feed"]
    let undo = app.buttons["Undo practice feed stop"]
    step("caregiver-practice-feed-start", flow: "caregivers") {
      press(app.navigationBars["Sync status"].buttons.firstMatch)
      openPracticeJournal()
      press(start)
      XCTAssertTrue(stop.waitForExistence(timeout: 10))
      XCTAssertFalse(start.exists)
    }
    step("caregiver-practice-feed-stop", flow: "caregivers") {
      press(stop)
      XCTAssertTrue(undo.waitForExistence(timeout: 10))
      XCTAssertTrue(start.exists)
    }
    step("caregiver-practice-feed-undo", flow: "caregivers") {
      press(undo)
      XCTAssertTrue(stop.waitForExistence(timeout: 10))
      XCTAssertFalse(undo.exists)
    }
  }

  @MainActor
  private func emptyPracticeJournal(_ mode: Mode) {
    launchCaregivers(
      mode, role: "owner", extra: ["-qaSyncOutage", "YES", "-qaEmptyPracticeJournal", "YES"])
    step("caregiver-practice-empty", flow: "caregivers") {
      openCaregivers()
      XCTAssertFalse(app.buttons["caregiverPracticeJournal"].exists)
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      openPracticeJournal()
      let latest = element("practiceEntryCount")
      XCTAssertTrue(latest.waitForExistence(timeout: 5))
      XCTAssertEqual(latest.label, "No practice entries yet")
      XCTAssertEqual(latest.value as? String, "0 practice entries")
    }
  }

  @MainActor
  private func openPracticeJournal() {
    let link = app.buttons["caregiverPracticeJournal"]
    XCTAssertTrue(link.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    press(link)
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
}

extension QATourTests {
  @MainActor
  private func ownerInvite(mode: Mode) {
    let quickExpiry = mode == .dark
    launchCaregivers(
      mode, role: "owner", signedOut: true, extra: quickExpiry ? ["-qaInviteExpires", "YES"] : [])
    step("caregiver-create", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(element("accountSignIn"))
      let name = app.textFields["caregiverName"]
      XCTAssertTrue(name.waitForExistence(timeout: 5))
      replace(name, with: "Sample")
      name.typeText("\n")
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverOwner").waitForExistence(timeout: 5))
      let owner = element("caregiverMemberSelf")
      XCTAssertTrue(owner.waitForExistence(timeout: 5))
      XCTAssertEqual(owner.label, "Sample (You), Owner")
      XCTAssertFalse(app.buttons["caregiverRemove"].exists)
    }
    if quickExpiry {
      step("caregiver-expired", flow: "caregivers") {
        press(app.buttons["caregiverInvite"])
        XCTAssertTrue(element("caregiverExpired").waitForExistence(timeout: 10))
        XCTAssertFalse(element("caregiverQR").exists)
      }
    }
    step("caregiver-invite", flow: "caregivers") {
      press(app.buttons[quickExpiry ? "caregiverNewCode" : "caregiverInvite"])
      let codeImage = element("caregiverQR")
      XCTAssertTrue(codeImage.waitForExistence(timeout: 5))
      XCTAssertTrue(codeImage.label.contains("expires"), "Invite missing spoken expiry")
    }
    step("caregiver-member-joined", flow: "caregivers") {
      press(app.buttons["caregiverRefresh"])
      let remove = app.buttons["caregiverRemove"]
      XCTAssertTrue(remove.waitForExistence(timeout: 5))
      XCTAssertEqual(remove.label, "Remove Partner")
    }
  }

  @MainActor
  private func sameAccount(_ mode: Mode) {
    launchCaregivers(mode, role: "join", extra: ["-qaSameAccount", "YES"])
    step("caregiver-same-account", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      let submit = app.buttons["caregiverSubmit"]
      XCTAssertTrue(submit.waitForExistence(timeout: 5))
      XCTAssertEqual(submit.label, "Join as Sample")
      XCTAssertFalse(app.textFields["caregiverName"].exists)
      press(submit)
      XCTAssertTrue(app.buttons["caregiverAdd"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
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
      let summary = element("caregiverSummary")
      XCTAssertTrue(summary.waitForExistence(timeout: 5))
      for word in ["132 entries", "Jan 3", "Jan 5"] {
        XCTAssertTrue(summary.label.contains(word), "Practice history summary missing \(word)")
      }
      XCTAssertTrue(app.buttons["caregiverAdd"].exists)
      XCTAssertTrue(app.buttons["caregiverArchive"].exists)
    }
    if archive { interruptArchive(mode, journal: journal) }
    finishJoin(archive: archive)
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
      XCTAssertEqual(choice.label, "Finish archiving your entries.")
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      XCTAssertFalse(app.buttons["caregiverArchive"].exists)
    }
  }

  @MainActor
  private func finishJoin(archive: Bool) {
    step(archive ? "caregiver-archived" : "caregiver-added", flow: "caregivers") {
      press(app.buttons[archive ? "caregiverResume" : "caregiverAdd"])
      XCTAssertTrue(element("caregiverJoined").waitForExistence(timeout: 10))
      let count = element("caregiverPracticeCount")
      XCTAssertTrue(count.waitForExistence(timeout: 5))
      XCTAssertTrue(count.label.contains(archive ? "1 entry" : "133 entries"))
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
