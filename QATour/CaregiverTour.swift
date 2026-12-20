import XCTest

extension QATourTests {
  @MainActor
  func caregivers(at mode: Mode) {
    syncStatus(at: mode)
    if mode != .ax5 { sharingExits(at: mode) }
    switch mode {
    case .light:
      ownerInvite(mode: mode, approve: true)
      joinInvite(mode: mode, archive: false)
      interruptedUpgrade(mode)
    case .dark:
      ownerInvite(mode: mode, approve: false)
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
  private func syncStatus(at mode: Mode) {
    launchCaregivers(mode, role: "owner", extra: ["-qaSyncOutage", "YES"])
    step("caregiver-sync-outage", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverCreate"])
      press(app.buttons["caregiverSubmit"])
      press(app.buttons["caregiverSyncStatus"])
      let failed = app.buttons["practiceSyncRetry"]
      XCTAssertTrue(failed.waitForExistence(timeout: 5))
      XCTAssertEqual(failed.label, "Couldn't sync. Tap to retry.")
      XCTAssertEqual(
        element("practiceClockWarning").label,
        "This iPhone's clock may be off. Check Date & Time in Settings.")
      XCTAssertTrue(app.staticTexts["2 practice entries"].waitForExistence(timeout: 5))
    }
    if mode == .light {
      step("caregiver-sync-offline-save", flow: "caregivers") {
        press(app.buttons["practiceAddEntry"])
        XCTAssertTrue(
          app.staticTexts["Wet diaper saved on this iPhone."].waitForExistence(timeout: 5))
        XCTAssertEqual(element("practiceEntryCount").label, "3 practice entries")
        XCTAssertTrue(app.buttons["practiceSyncRetry"].exists)
      }
    }
    step("caregiver-sync-diagnostics", flow: "caregivers") {
      press(app.buttons["practiceSyncDiagnostics"])
      let paused = element("practiceServerWarning")
      XCTAssertTrue(paused.waitForExistence(timeout: 5))
      XCTAssertEqual(paused.label, "Sync server not responding (it may be paused)")
      let pending = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label == %@ AND value == %@", "Pending entries", mode == .light ? "3" : "2")
      ).firstMatch
      XCTAssertTrue(pending.exists)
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
    if mode == .light { practiceFeedTimer() }
  }

  @MainActor
  private func practiceFeedTimer() {
    let start = app.buttons["Start practice feed"]
    let stop = app.buttons["Stop practice feed"]
    let undo = app.buttons["Undo practice feed stop"]
    step("caregiver-practice-feed-start", flow: "caregivers") {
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

  @MainActor
  private func ownerInvite(mode: Mode, approve: Bool) {
    let quickExpiry = !approve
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
    step("caregiver-request", flow: "caregivers") {
      press(app.buttons["caregiverRefresh"])
      XCTAssertTrue(element("caregiverRequest").waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["caregiverApprove"].exists)
      XCTAssertTrue(app.buttons["caregiverDecline"].exists)
    }
    step(approve ? "caregiver-approved" : "caregiver-declined", flow: "caregivers") {
      press(app.buttons[approve ? "caregiverApprove" : "caregiverDecline"])
      XCTAssertTrue(element("caregiverOwner").waitForExistence(timeout: 5))
      XCTAssertTrue(element("caregiverRequest").waitForNonExistence(timeout: 5))
    }
  }

  @MainActor
  private func joinInvite(mode: Mode, archive: Bool) {
    let journal = UUID()
    let fixture = archive ? [] : ["-qaJoinConflict", "YES"]
    launchCaregivers(mode, role: "join", journal: journal, signedOut: true, extra: fixture)
    step("caregiver-waiting", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      press(element("accountSignIn"))
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverWaiting").waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["caregiverLeave"].exists)
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      XCTAssertFalse(app.buttons["caregiverArchive"].exists)
    }
    if !archive {
      launchCaregivers(mode, role: "join", journal: journal, extra: fixture)
      step("caregiver-pending-relaunch", flow: "caregivers") {
        openCaregivers()
        XCTAssertTrue(element("caregiverWaiting").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["caregiverJoin"].exists)
        XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      }
    }
    let approved = fixture + ["-qaJoinApproved", "YES"]
    launchCaregivers(
      mode, role: "join", journal: journal,
      extra: approved + (archive ? ["-qaInterruptFetch", "YES"] : []))
    step("caregiver-history-choice", flow: "caregivers") {
      openCaregivers()
      let summary = element("caregiverSummary")
      XCTAssertTrue(summary.waitForExistence(timeout: 5), "Join not resumed after approval")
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
    launchCaregivers(mode, role: "join", journal: journal, extra: ["-qaJoinApproved", "YES"])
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
