import XCTest
import notify

extension QuickLogScreenshotTests {

  @MainActor
  func captureRow(
    _ row: XCUIElement, in app: XCUIApplication, name: String
  ) throws {
    let scroll = app.scrollViews.firstMatch
    XCTAssertTrue(settled(row))
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = min(app.frame.maxY, scroll.frame.maxY)
    for _ in 0..<4 where row.frame.minY < top { drag(scroll, from: 0.35, to: 0.6) }
    for _ in 0..<4 where row.frame.maxY > bottom { drag(scroll, from: 0.7, to: 0.45) }
    if row.elementType == .button { XCTAssertTrue(row.isHittable) }
    XCTAssertGreaterThanOrEqual(row.frame.minY, top)
    XCTAssertLessThanOrEqual(row.frame.maxY, bottom)
    try shoot(app, scroll: scroll, named: name)
  }

  /// Opens the alert once per mode: one that is up when the mode changes keeps some of its old colors. Leaves it open.
  @MainActor
  private func captureAlert(
    _ app: XCUIApplication, from trigger: XCUIElement, action: String, name: String
  ) throws {
    try shoot(
      app, scroll: app.alerts.firstMatch, named: name,
      enter: { mode in
        if app.alerts.firstMatch.exists {
          tapWhenEnabled(app.alerts.buttons["Cancel"])
          XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: Self.busyTimeout))
        }
        show(mode)
        tapWhenEnabled(trigger)
        XCTAssertTrue(settled(app.alerts.buttons[action]))
        XCTAssertTrue(app.alerts.buttons[action].isHittable)
      })
  }

  @MainActor
  func captureConfirmation(
    _ app: XCUIApplication, action: XCUIElement, name: String
  ) throws {
    XCTAssertTrue(action.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(action))
    XCTAssertTrue(action.isHittable)
    try shoot(app, named: name)  // No gutter check: system alerts dim it.
  }

  @MainActor
  private func ownerOff(_ app: XCUIApplication) throws {
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = app.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync with caregivers", in: app)
    XCTAssertEqual(toggle.value as? String, "1")
    try captureRow(toggle, in: app, name: "caregiver-light-switch-on")
    tapWhenEnabled(toggle)
    let end = app.buttons["confirmEndSharing"]
    waitForLabel(end, "End sharing", in: app)
    XCTAssertTrue(app.staticTexts["End sharing for everyone?"].exists)
    try captureConfirmation(app, action: end, name: "caregiver-light-end-sharing")
    tapWhenEnabled(app.buttons["Cancel"])
    XCTAssertTrue(end.waitForNonExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    tapWhenEnabled(toggle)
    verifyExitRetry(app, confirm: end)
  }

  @MainActor
  func captureCaregivers() throws {
    try ownerSetup()
    try cameraDenied()
    try confirmIdentity()
    try guestSetup()
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func ownerSetup() throws {
    let owner = try openCaregivers(
      role: "owner", signedOut: true,
      extra: ["-qaInviteExpires", "YES", "-qaHoldPeer", "YES", "-qaFailFirstExit", "YES"])
    let scroll = owner.scrollViews.firstMatch
    let join = owner.buttons["caregiverJoin"]
    XCTAssertTrue(join.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(join))
    XCTAssertTrue(join.isHittable)
    XCTAssertEqual(join.label, "Join a partner’s log")
    XCTAssertEqual(join.value as? String, "I have a code")
    let create = owner.buttons["caregiverCreate"]
    XCTAssertTrue(create.isHittable)
    XCTAssertEqual(create.label, "Create a shared log")
    XCTAssertEqual(create.value as? String, "I’ll show the code")
    try shoot(owner, scroll: scroll, named: "caregiver-light-home")
    tapWhenEnabled(create)
    let signIn = element("accountSignIn", in: owner)
    XCTAssertTrue(signIn.waitForExistence(timeout: 10))
    try captureRow(signIn, in: owner, name: "caregiver-light-signin")
    tapWhenEnabled(signIn)
    let upload = element("caregiverUpload", in: owner)
    waitForLabel(
      upload,
      """
      Your existing and new entries will upload. They may include entries and notes from \
      earlier shared logs. Entries you already removed stay on this iPhone.
      """,
      in: owner)
    let submit = owner.buttons["caregiverSubmit"]
    XCTAssertLessThanOrEqual(upload.frame.maxY, submit.frame.minY)
    try captureRow(submit, in: owner, name: "caregiver-light-create")
    tapWhenEnabled(submit)
    try captureInvite(owner)
  }

  @MainActor
  private func captureInvite(_ owner: XCUIApplication) throws {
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
    try captureRow(show, in: owner, name: "caregiver-light-disclosure")
    tapWhenEnabled(show)
    XCTAssertTrue(element("caregiverExpired", in: owner).waitForExistence(timeout: 10))
    XCTAssertFalse(code.exists)
    let renew = owner.buttons["caregiverNewCode"]
    XCTAssertEqual(renew.label, "Show a new code")
    try captureRow(renew, in: owner, name: "caregiver-light-expired")
    tapWhenEnabled(renew)
    XCTAssertTrue(code.waitForExistence(timeout: 10))
    try captureRow(code, in: owner, name: "caregiver-light-invite")
    XCTAssertTrue(owner.frame.contains(code.frame))
    // Busy runners took 11–12 s to get here (#602 run 51246554921). Join only after the QR checks.
    notify_post("com.kivarsha.changelog.qa-peer-join")

    let remove = owner.buttons["caregiverRemove"]
    waitForLabel(remove, "Remove Partner", in: owner)
    waitForLabel(element("caregiverMemberSelf", in: owner), "Caregiver (You), Owner", in: owner)
    waitForLabel(element("caregiverMemberPeer", in: owner), "Partner, Partner", in: owner)
    XCTAssertFalse(code.exists)
    XCTAssertTrue(start.exists)
    try captureRow(remove, in: owner, name: "caregiver-light-members")
    try captureAlert(
      owner, from: remove, action: "Remove", name: "caregiver-light-remove-confirm")
    tapWhenEnabled(owner.alerts.buttons["Cancel"])
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    try ownerOff(owner)
    owner.terminate()
  }

  /// Same width as other sheets' primary button. Its letters once touched the edges (#722).
  @MainActor
  private func assertFillsSheet(_ button: XCUIElement, in app: XCUIApplication) {
    let sheet = app.navigationBars["Scan invite"].frame
    XCTAssertEqual(button.frame.minX - sheet.minX, 16, accuracy: 1, "left margin")
    XCTAssertEqual(sheet.maxX - button.frame.maxX, 16, accuracy: 1, "right margin")
    XCTAssertGreaterThanOrEqual(button.frame.height, 60)
  }

  @MainActor
  private func cameraDenied() throws {
    let app = try openCaregivers(role: "join", extra: ["-qaCamera", "denied"])
    tapWhenEnabled(app.buttons["caregiverJoin"])
    let settings = app.buttons["caregiverCameraSettings"]
    waitForLabel(settings, "Open Settings", in: app)
    XCTAssertTrue(settled(settings))
    XCTAssertTrue(settings.isHittable)
    assertFillsSheet(settings, in: app)
    try shoot(
      app, scroll: app, named: "caregiver-light-denied")
    app.terminate()
  }

  @MainActor
  private func confirmIdentity() throws {
    let app = try openCaregivers(
      role: "join", extra: ["-qaInvalidScan", "YES", "-qaSameAccount", "YES"])
    tapWhenEnabled(app.buttons["caregiverJoin"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    let retry = app.buttons["caregiverScanAgain"]
    waitForLabel(retry, "Scan again", in: app)
    XCTAssertTrue(element("caregiverError", in: app).label.contains("Ask your partner"))
    XCTAssertFalse(app.buttons["caregiverSubmit"].exists)
    try captureRow(retry, in: app, name: "caregiver-light-invalid")
    tapWhenEnabled(retry)
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    let submit = app.buttons["caregiverSubmit"]
    waitForLabel(submit, "Join as Sage", in: app)
    XCTAssertFalse(app.textFields["caregiverName"].exists)
    try captureRow(submit, in: app, name: "caregiver-light-confirm")
    app.terminate()
  }
}

extension QuickLogScreenshotTests {
  @MainActor
  private func guestSetup() throws {
    let journal = UUID()
    let guest = try caregiverSettings(
      role: "join", signedOut: true,
      extra: ["-qaCamera", "explain", "-qaInterruptFetch", "YES"], journal: journal)
    let toggle = guest.switches["settingsSyncSwitch"]
    waitForLabel(toggle, "Sync with caregivers", in: guest)
    XCTAssertEqual(toggle.value as? String, "0")
    try captureRow(toggle, in: guest, name: "caregiver-light-switch")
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
    assertFillsSheet(request, in: guest)
    try shoot(guest, scroll: guest, named: "caregiver-light-camera")
    tapWhenEnabled(request)
    let scan = guest.buttons["caregiverFakeScan"]
    XCTAssertTrue(scan.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(scan))
    try shoot(guest, scroll: guest, named: "caregiver-light-scan")
    tapWhenEnabled(scan)
    XCTAssertTrue(guest.textFields["caregiverName"].waitForExistence(timeout: 10))
    let submit = guest.buttons["caregiverSubmit"]
    try captureRow(submit, in: guest, name: "caregiver-light-join")
    tapWhenEnabled(submit)
    try finishGuest(guest, journal: journal)
  }

  @MainActor
  private func finishGuest(
    _ guest: XCUIApplication, journal: UUID
  ) throws {
    let summary = "132 entries · Jan 3 to Jan 5"
    waitForLabel(element("caregiverSummary", in: guest), summary, in: guest)
    let add = guest.buttons["caregiverAdd"]
    XCTAssertTrue(settled(add))
    XCTAssertTrue(guest.buttons["caregiverArchive"].isHittable)
    try shoot(
      guest, scroll: guest.scrollViews.firstMatch, named: "caregiver-light-choice")
    tapWhenEnabled(add)
    XCTAssertTrue(element("caregiverError", in: guest).waitForExistence(timeout: 10))
    guest.terminate()

    let resumed = try openCaregivers(
      role: "join", extra: ["-qaFailFirstExit", "YES"], journal: journal)
    waitForLabel(element("caregiverResumeChoice", in: resumed), "Add to the log", in: resumed)
    XCTAssertEqual(element("caregiverSummary", in: resumed).label, summary)
    let button = resumed.buttons["caregiverResume"]
    try captureRow(button, in: resumed, name: "caregiver-light-resume")
    tapWhenEnabled(button)
    try leaveGuest(resumed)
  }

  @MainActor
  private func leaveGuest(_ guest: XCUIApplication) throws {
    let partner = element("caregiverMemberSelf", in: guest)
    waitForLabel(partner, "Partner (You), Partner", in: guest)
    waitForLabel(element("caregiverMemberPeer", in: guest), "Owner, Owner", in: guest)
    XCTAssertTrue(settled(partner))
    XCTAssertFalse(guest.buttons["caregiverRemove"].exists)
    try shoot(
      guest, scroll: guest.scrollViews.firstMatch, named: "caregiver-light-partner-members")
    tapWhenEnabled(guest.navigationBars["Caregivers"].buttons.firstMatch)
    let toggle = guest.switches["settingsSyncSwitch"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    for _ in 0..<4 where !toggle.isHittable { guest.scrollViews["settingsScroll"].swipeUp() }
    try captureAlert(guest, from: toggle, action: "Leave", name: "caregiver-light-leave-confirm")
    verifyExitRetry(guest, confirm: guest.alerts.buttons["Leave"])
    tapWhenEnabled(guest.buttons["settingsCaregivers"])
    let join = guest.buttons["caregiverJoin"]
    waitForLabel(join, "Join a partner’s log", in: guest)
    XCTAssertEqual(join.value as? String, "Scan a new invite")
    try captureRow(join, in: guest, name: "caregiver-light-ended")
  }

  @MainActor
  func openCaregivers(
    role: String, signedOut: Bool = false, extra: [String] = [],
    journal: UUID = UUID()
  ) throws -> XCUIApplication {
    let app = try caregiverSettings(
      role: role, signedOut: signedOut, extra: extra, journal: journal)
    let link = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(link)
    return app
  }

  @MainActor
  private func caregiverSettings(
    role: String, signedOut: Bool, extra: [String], journal: UUID = UUID()
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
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
