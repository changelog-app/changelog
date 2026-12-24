import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func testSharingStatusLight() throws {
    try captureSharingStatus(.light)
  }

  @MainActor
  func testSharingStatusDark() throws {
    try captureSharingStatus(.dark)
  }

  @MainActor
  private func captureSharingStatus(_ palette: Palette) throws {
    let cases = [
      ("alone", "Just you · Synced"),
      ("synced", "Shared with Sage · Synced"),
      ("waiting", "Shared with Sage · Waiting to sync"),
      ("offline", "Last shared with Sage · Offline"),
      ("failed", "Shared with Sage · Couldn’t sync"),
    ]
    for (state, expected) in cases {
      let extra = state == "failed" ? ["-qaSyncOutage", "YES"] : []
      let app = try openCaregivers(
        palette, role: "owner", extra: ["-qaSharingStatus", state] + extra)
      tapWhenEnabled(app.buttons["caregiverCreate"])
      tapWhenEnabled(app.buttons["caregiverSubmit"])
      let status = app.buttons.matching(identifier: "caregiverSyncStatus")
        .matching(NSPredicate(format: "value CONTAINS %@", "Practice · \(expected)")).firstMatch
      XCTAssertTrue(status.waitForExistence(timeout: Self.busyTimeout), expected)
      XCTAssertEqual(status.label, "Sync status")
      let value = try XCTUnwrap(status.value as? String)
      XCTAssertTrue(value.contains("Last synced"))
      XCTAssertTrue(value.contains(state == "waiting" ? "Never" : "2026"))
      if state == "offline" { XCTAssertTrue(value.contains("2 entries waiting")) }
      if state == "offline" || state == "failed" {
        XCTAssertTrue(app.buttons["caregiverRetrySync"].exists)
      }
      let suffix = "\(palette.rawValue)-\(state)"
      add(try captureRow(status, in: app, name: "caregiver-status-\(suffix)", palette: palette))
      if state == "failed" { try capturePracticeJournal(app, palette: palette, status: value) }

      tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
      let settings = app.buttons["settingsCaregivers"]
      XCTAssertTrue(settings.waitForExistence(timeout: Self.busyTimeout))
      XCTAssertEqual(settings.label, "Caregivers")
      XCTAssertEqual(settings.value as? String, value)
      XCTAssertEqual(app.switches["settingsSyncSwitch"].value as? String, "1")
      add(try captureRow(settings, in: app, name: "settings-status-\(suffix)", palette: palette))
      app.terminate()
    }
  }

  @MainActor
  private func capturePracticeJournal(
    _ app: XCUIApplication, palette: Palette, status: String
  ) throws {
    let journal = app.buttons["caregiverPracticeJournal"]
    add(
      try captureRow(
        journal, in: app, name: "caregiver-\(palette.rawValue)-practice-link", palette: palette))
    tapWhenEnabled(journal)
    let latest = element("practiceEntryCount", in: app)
    XCTAssertTrue(latest.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertEqual(latest.value as? String, "2 practice entries")
    XCTAssertEqual(element("practiceJournalSyncStatus", in: app).value as? String, status)
    XCTAssertTrue(app.buttons["practiceAddEntry"].isHittable)
    XCTAssertTrue(app.buttons["Start practice feed"].isHittable)
    add(
      try capture(
        app, scroll: app.scrollViews.firstMatch,
        named: "caregiver-\(palette.rawValue)-practice-journal", palette: palette))
    tapWhenEnabled(app.navigationBars["Practice journal"].buttons.firstMatch)
  }

  @MainActor
  func captureRow(
    _ row: XCUIElement, in app: XCUIApplication, name: String, palette: Palette
  ) throws -> XCTAttachment {
    let scroll = app.scrollViews.firstMatch
    XCTAssertTrue(settled(row))
    let bottom = min(app.frame.maxY, scroll.frame.maxY)
    for _ in 0..<4 where row.frame.maxY > bottom { drag(scroll, from: 0.7, to: 0.45) }
    if row.elementType == .button { XCTAssertTrue(row.isHittable) }
    XCTAssertGreaterThanOrEqual(row.frame.minY, app.navigationBars.firstMatch.frame.maxY)
    XCTAssertLessThanOrEqual(row.frame.maxY, bottom)
    return try capture(app, scroll: scroll, named: name, palette: palette)
  }

  @MainActor
  func captureConfirmation(
    _ app: XCUIApplication, action: XCUIElement, name: String
  ) -> XCTAttachment {
    XCTAssertTrue(action.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(action))
    XCTAssertTrue(action.isHittable)
    // System alerts dim the gutter sampled by capture(_:scroll:named:palette:).
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    return shot
  }

  @MainActor
  private func ownerOff(_ app: XCUIApplication, palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = app.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync practice entries", in: app)
    XCTAssertEqual(toggle.value as? String, "1")
    let enabled = try captureRow(toggle, in: app, name: "\(prefix)-switch-on", palette: palette)
    tapWhenEnabled(toggle)
    let end = app.buttons["confirmEndSharing"]
    waitForLabel(end, "End sharing", in: app)
    XCTAssertTrue(app.staticTexts["End sharing for everyone?"].exists)
    let sheet = captureConfirmation(app, action: end, name: "\(prefix)-end-sharing")
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(end.waitForNonExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    tapWhenEnabled(toggle)
    verifyExitRetry(app, confirm: end)
    return [enabled, sheet]
  }

  @MainActor
  func captureCaregivers(_ palette: Palette) throws -> [XCTAttachment] {
    try ownerSetup(palette) + cameraDenied(palette) + confirmIdentity(palette) + guestSetup(palette)
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func ownerSetup(_ palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let owner = try openCaregivers(
      palette, role: "owner", signedOut: true,
      extra: ["-qaInviteExpires", "YES", "-qaHoldPeer", "YES", "-qaFailFirstExit", "YES"])
    let scroll = owner.scrollViews.firstMatch
    let join = owner.buttons["caregiverJoin"]
    XCTAssertTrue(join.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(join))
    XCTAssertTrue(join.isHittable)
    XCTAssertEqual(join.label, "Scan an invite")
    XCTAssertEqual(join.value as? String, "I have a code")
    let create = owner.buttons["caregiverCreate"]
    XCTAssertTrue(create.isHittable)
    XCTAssertEqual(create.label, "Start a practice log")
    XCTAssertEqual(create.value as? String, "I’ll show the code")
    let home = try capture(owner, scroll: scroll, named: "\(prefix)-home", palette: palette)
    tapWhenEnabled(create)
    let signIn = element("accountSignIn", in: owner)
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    let login = try captureRow(signIn, in: owner, name: "\(prefix)-signin", palette: palette)
    tapWhenEnabled(signIn)
    let upload = element("caregiverUpload", in: owner)
    waitForLabel(
      upload, "Only new practice entries upload. Entries already on this iPhone stay here.",
      in: owner)
    let submit = owner.buttons["caregiverSubmit"]
    XCTAssertLessThanOrEqual(upload.frame.maxY, submit.frame.minY)
    let profile = try captureRow(submit, in: owner, name: "\(prefix)-create", palette: palette)
    tapWhenEnabled(submit)
    return try [home, login, profile] + captureInvite(owner, palette: palette)
  }

  @MainActor
  private func captureInvite(_ owner: XCUIApplication, palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let scroll = owner.scrollViews.firstMatch
    let start = owner.buttons["caregiverInvite"]
    XCTAssertTrue(start.waitForExistence(timeout: Self.busyTimeout))
    for _ in 0..<4 where !start.isHittable { drag(scroll, from: 0.72, to: 0.38) }
    tapWhenEnabled(start)
    let show = owner.buttons["caregiverShowCode"]
    XCTAssertTrue(show.waitForExistence(timeout: 10))
    let warning = element("caregiverDisclosure", in: owner)
    XCTAssertTrue(warning.label.contains("read this log immediately"))
    XCTAssertLessThanOrEqual(warning.frame.maxY, show.frame.minY)
    let code = element("caregiverQR", in: owner)
    XCTAssertFalse(code.exists)
    let disclosure = try captureRow(show, in: owner, name: "\(prefix)-disclosure", palette: palette)
    tapWhenEnabled(show)
    XCTAssertTrue(element("caregiverExpired", in: owner).waitForExistence(timeout: 10))
    XCTAssertFalse(code.exists)
    let renew = owner.buttons["caregiverNewCode"]
    XCTAssertEqual(renew.label, "Show a new code")
    let expired = try captureRow(renew, in: owner, name: "\(prefix)-expired", palette: palette)
    tapWhenEnabled(renew)
    XCTAssertTrue(code.waitForExistence(timeout: 10))
    let invite = try captureRow(code, in: owner, name: "\(prefix)-invite", palette: palette)
    XCTAssertTrue(owner.frame.contains(code.frame))
    // Busy runners took 11–12 s to get here (#602 run 51246554921). Join only after the QR checks.
    notify_post("com.kivarsha.changelog.qa-peer-join")

    let remove = owner.buttons["caregiverRemove"]
    waitForLabel(remove, "Remove Partner", in: owner)
    waitForLabel(element("caregiverMemberSelf", in: owner), "Caregiver (You), Owner", in: owner)
    waitForLabel(element("caregiverMemberPeer", in: owner), "Partner, Partner", in: owner)
    XCTAssertFalse(code.exists)
    XCTAssertTrue(start.exists)
    let members = try captureRow(remove, in: owner, name: "\(prefix)-members", palette: palette)
    tapWhenEnabled(remove)
    let confirm = captureConfirmation(
      owner, action: owner.alerts.buttons["Remove"], name: "\(prefix)-remove-confirm")
    tapWhenEnabled(owner.alerts.buttons["Cancel"])
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    let sharing = try ownerOff(owner, palette: palette)
    owner.terminate()
    return [disclosure, expired, invite, members, confirm] + sharing
  }

  @MainActor
  private func cameraDenied(_ palette: Palette) throws -> [XCTAttachment] {
    let app = try openCaregivers(palette, role: "join", extra: ["-qaCamera", "denied"])
    tapWhenEnabled(app.buttons["caregiverJoin"])
    let settings = app.buttons["caregiverCameraSettings"]
    waitForLabel(settings, "Open Settings", in: app)
    XCTAssertTrue(settled(settings))
    XCTAssertTrue(settings.isHittable)
    XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
    let shot = try capture(
      app, scroll: app, named: "caregiver-\(palette.rawValue)-denied", palette: palette)
    app.terminate()
    return [shot]
  }

  @MainActor
  private func confirmIdentity(_ palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let app = try openCaregivers(
      palette, role: "join", extra: ["-qaInvalidScan", "YES", "-qaSameAccount", "YES"])
    tapWhenEnabled(app.buttons["caregiverJoin"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    let retry = app.buttons["caregiverScanAgain"]
    waitForLabel(retry, "Scan again", in: app)
    XCTAssertTrue(element("caregiverError", in: app).label.contains("Ask your partner"))
    XCTAssertFalse(app.buttons["caregiverSubmit"].exists)
    let invalid = try captureRow(retry, in: app, name: "\(prefix)-invalid", palette: palette)
    tapWhenEnabled(retry)
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    let submit = app.buttons["caregiverSubmit"]
    waitForLabel(submit, "Join as Sage", in: app)
    XCTAssertFalse(app.textFields["caregiverName"].exists)
    let confirm = try captureRow(submit, in: app, name: "\(prefix)-confirm", palette: palette)
    app.terminate()
    return [invalid, confirm]
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func guestSetup(_ palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let journal = UUID()
    let guest = try caregiverSettings(
      palette, role: "join", signedOut: true,
      extra: ["-qaCamera", "explain", "-qaInterruptFetch", "YES"], journal: journal)
    let toggle = guest.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync practice entries", in: guest)
    XCTAssertEqual(toggle.value as? String, "0")
    let settings = try captureRow(toggle, in: guest, name: "\(prefix)-switch", palette: palette)
    tapWhenEnabled(toggle)
    XCTAssertTrue(guest.navigationBars["Account"].waitForExistence(timeout: 10))
    tapWhenEnabled(guest.navigationBars["Account"].buttons.firstMatch)
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "0")
    tapWhenEnabled(toggle)
    let signIn = element("accountSignIn", in: guest)
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    for _ in 0..<4 where !signIn.isHittable { guest.scrollViews.firstMatch.swipeUp() }
    tapWhenEnabled(signIn)
    XCTAssertTrue(guest.navigationBars["Caregivers"].waitForExistence(timeout: 10))
    tapWhenEnabled(guest.buttons["caregiverJoin"])
    let request = guest.buttons["caregiverCameraContinue"]
    XCTAssertTrue(request.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(request))
    XCTAssertGreaterThanOrEqual(request.frame.height, 44)
    let camera = try capture(guest, scroll: guest, named: "\(prefix)-camera", palette: palette)
    tapWhenEnabled(request)
    let scan = guest.buttons["caregiverFakeScan"]
    XCTAssertTrue(scan.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(scan))
    let scanner = try capture(guest, scroll: guest, named: "\(prefix)-scan", palette: palette)
    tapWhenEnabled(scan)
    XCTAssertTrue(guest.textFields["caregiverName"].waitForExistence(timeout: 10))
    let submit = guest.buttons["caregiverSubmit"]
    let join = try captureRow(submit, in: guest, name: "\(prefix)-join", palette: palette)
    tapWhenEnabled(submit)
    let remaining = try finishGuest(guest, palette: palette, journal: journal)
    return [settings, camera, scanner, join] + remaining
  }

  @MainActor
  private func finishGuest(
    _ guest: XCUIApplication, palette: Palette, journal: UUID
  ) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let summary = "132 practice entries · Jan 3 to Jan 5"
    waitForLabel(element("caregiverSummary", in: guest), summary, in: guest)
    let add = guest.buttons["caregiverAdd"]
    XCTAssertTrue(settled(add))
    XCTAssertTrue(guest.buttons["caregiverArchive"].isHittable)
    let choice = try capture(
      guest, scroll: guest.scrollViews.firstMatch, named: "\(prefix)-choice", palette: palette)
    tapWhenEnabled(add)
    XCTAssertTrue(element("caregiverError", in: guest).waitForExistence(timeout: 10))
    guest.terminate()

    let resumed = try openCaregivers(
      palette, role: "join", extra: ["-qaFailFirstExit", "YES"], journal: journal)
    waitForLabel(element("caregiverResumeChoice", in: resumed), "Add to the log", in: resumed)
    XCTAssertEqual(element("caregiverSummary", in: resumed).label, summary)
    let button = resumed.buttons["caregiverResume"]
    let resume = try captureRow(button, in: resumed, name: "\(prefix)-resume", palette: palette)
    tapWhenEnabled(button)
    return try [choice, resume] + leaveGuest(resumed, palette: palette)
  }

  @MainActor
  private func leaveGuest(_ guest: XCUIApplication, palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let partner = element("caregiverMemberSelf", in: guest)
    waitForLabel(partner, "Partner (You), Partner", in: guest)
    waitForLabel(element("caregiverMemberPeer", in: guest), "Owner, Owner", in: guest)
    XCTAssertTrue(settled(partner))
    XCTAssertFalse(guest.buttons["caregiverRemove"].exists)
    let partnerMembers = try capture(
      guest, scroll: guest.scrollViews.firstMatch, named: "\(prefix)-partner-members",
      palette: palette)
    tapWhenEnabled(guest.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = guest.switches["settingsSyncSwitch"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    for _ in 0..<4 where !toggle.isHittable { guest.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(toggle)
    let confirm = captureConfirmation(
      guest, action: guest.alerts.buttons["Leave"], name: "\(prefix)-leave-confirm")
    verifyExitRetry(guest, confirm: guest.alerts.buttons["Leave"])
    tapWhenEnabled(guest.buttons["settingsCaregivers"])
    let join = guest.buttons["caregiverJoin"]
    waitForLabel(join, "Join a partner’s log", in: guest)
    XCTAssertEqual(join.value as? String, "Scan a new invite")
    let ended = try captureRow(join, in: guest, name: "\(prefix)-ended", palette: palette)
    return [partnerMembers, confirm, ended]
  }

  @MainActor
  func openCaregivers(
    _ palette: Palette, role: String, signedOut: Bool = false, extra: [String] = [],
    journal: UUID = UUID()
  ) throws -> XCUIApplication {
    let app = try caregiverSettings(
      palette, role: role, signedOut: signedOut, extra: extra, journal: journal)
    let link = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(link)
    return app
  }

  @MainActor
  private func caregiverSettings(
    _ palette: Palette, role: String, signedOut: Bool, extra: [String], journal: UUID = UUID()
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", journal.uuidString, "-qaCaregivers", role,
        signedOut ? "--fake-account-signed-out" : "--fake-account-signed-in",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
    if extra.contains("-qaCamera") { assertBuiltCameraPrompt(in: element("qaProbe", in: app)) }
    tapWhenEnabled(app.buttons["settings"])
    return app
  }
}
