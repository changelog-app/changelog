import XCTest

extension QATourTests {
  @MainActor
  func caregivers(at mode: Mode) {
    switch mode {
    case .light:
      ownerInvite(mode: mode, approve: true)
      joinInvite(mode: mode, archive: false)
      launchCaregivers(mode, role: "owner", extra: ["-qaUpgradeFailure", "YES"])
      step("caregiver-upgrade-failed", flow: "caregivers") {
        openCaregivers()
        press(app.buttons["caregiverCreate"])
        press(app.buttons["caregiverSubmit"])
        XCTAssertTrue(element("caregiverError").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["caregiverInvite"].exists)
      }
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
  private func launchCaregivers(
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
  private func openCaregivers() {
    press(app.tabBars.buttons["More"])
    press(app.buttons["moreCaregivers"])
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
    launchCaregivers(mode, role: "join", journal: journal, signedOut: true)
    step("caregiver-waiting", flow: "caregivers") {
      openCaregivers()
      press(app.buttons["caregiverJoin"])
      press(app.buttons["caregiverFakeScan"])
      press(element("accountSignIn"))
      press(app.buttons["caregiverSubmit"])
      XCTAssertTrue(element("caregiverWaiting").waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      XCTAssertFalse(app.buttons["caregiverArchive"].exists)
    }
    if !archive {
      launchCaregivers(mode, role: "join", journal: journal)
      step("caregiver-pending-relaunch", flow: "caregivers") {
        openCaregivers()
        XCTAssertTrue(element("caregiverWaiting").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["caregiverJoin"].exists)
        XCTAssertFalse(app.buttons["caregiverAdd"].exists)
      }
    }
    launchCaregivers(mode, role: "join", journal: journal, extra: ["-qaJoinApproved", "YES"])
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
    step(archive ? "caregiver-archived" : "caregiver-added", flow: "caregivers") {
      press(app.buttons[archive ? "caregiverArchive" : "caregiverAdd"])
      XCTAssertTrue(element("caregiverJoined").waitForExistence(timeout: 10))
      let count = element("caregiverPracticeCount")
      XCTAssertTrue(count.waitForExistence(timeout: 5))
      XCTAssertTrue(count.label.contains(archive ? "1 entry" : "133 entries"))
      XCTAssertFalse(app.buttons["caregiverAdd"].exists)
    }
    if archive { archivePreview() }
  }

  @MainActor
  private func archivePreview() {
    step("caregiver-archive-export", flow: "caregivers") {
      press(app.tabBars.buttons["Today"])
      press(app.buttons["journalMenu"])
      press(app.buttons["backupSettings"])
      press(app.buttons["backupArchivedEntries"])
      XCTAssertTrue(app.buttons["backupShare"].waitForExistence(timeout: 5))
      XCTAssertEqual(element("backupCount").label, "132 events")
      for day in ["Jan 3", "Jan 5"] {
        XCTAssertTrue(element("backupRange").label.contains(day))
      }
    }
  }
}
