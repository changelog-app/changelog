import XCTest
import notify

/// Only the whole way shows it: entries go to another phone, or an invite is on screen, before the parent read what
/// that means. The own history or the partner's entries are missing after joining. Or nobody can remove a partner,
/// end sharing or leave.
extension QuickLogScreenshotTests {
  @MainActor
  func testSharing() throws {
    try shareAsOwner()
    try joinAsPartner()
  }

  @MainActor
  private func shareAsOwner() throws {
    let app = try openCaregivers(role: "owner", extra: ["-qaHoldPeer", "YES"])
    let page = app.scrollViews.firstMatch
    tapWhenEnabled(app.buttons["caregiverCreate"])
    let submit = app.buttons["caregiverSubmit"]
    try read("caregiverUpload", before: submit, in: app)
    try shoot(app, scroll: page, named: "caregiver-light-create")
    tapWhenEnabled(submit)

    let invite = app.buttons["caregiverInvite"]
    XCTAssertTrue(invite.waitForExistence(timeout: Self.busyTimeout))
    reach(invite, in: page)
    tapWhenEnabled(invite)
    let show = app.buttons["caregiverShowCode"]
    try read("caregiverDisclosure", before: show, in: app)
    let code = element("caregiverQR", in: app)
    XCTAssertFalse(code.exists, "The invite shows before its warning was read")
    tapWhenEnabled(show)
    XCTAssertTrue(code.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(app.frame.contains(code.frame), "The code is cut off")
    try shoot(app, scroll: page, named: "caregiver-light-invite")
    // Join only after the code was checked: busy runners took 11 to 12 s to get here (#602 run 51246554921).
    notify_post("com.kivarsha.changelog.qa-peer-join")

    let peer = element("caregiverMemberPeer", in: app)
    let remove = app.buttons["caregiverRemove"]
    XCTAssertTrue(remove.waitForExistence(timeout: Self.busyTimeout), "Nobody can remove them")
    XCTAssertTrue(peer.exists)
    try shoot(app, scroll: page, named: "caregiver-light-members")
    reach(remove, in: page)
    tapWhenEnabled(remove)
    tapWhenEnabled(app.alerts.buttons["Remove"])
    XCTAssertTrue(peer.waitForNonExistence(timeout: Self.busyTimeout), "The partner stayed")

    goBack(from: "Caregivers", in: app)
    waitForSync("1", in: app)
    tapWhenEnabled(app.switches["settingsSyncSwitch"])
    tapWhenEnabled(app.buttons["confirmEndSharing"])
    waitForSync("0", in: app)
    app.terminate()
  }

  @MainActor
  private func joinAsPartner() throws {
    let app = try openCaregivers(
      role: "join", extra: ["-qaCamera", "explain", "-qaInterruptFetch", "YES"])
    let page = app.scrollViews.firstMatch
    tapWhenEnabled(app.buttons["caregiverJoin"])
    tapWhenEnabled(app.buttons["caregiverCameraContinue"])
    tapWhenEnabled(app.buttons["caregiverFakeScan"])
    let submit = app.buttons["caregiverSubmit"]
    XCTAssertTrue(submit.waitForExistence(timeout: Self.busyTimeout))
    reach(submit, in: page)
    tapWhenEnabled(submit)
    let add = app.buttons["caregiverAdd"]
    XCTAssertTrue(add.waitForExistence(timeout: Self.busyTimeout), "Joined without a choice")
    reach(app.buttons["caregiverArchive"], in: page)
    try shoot(app, scroll: page, named: "caregiver-light-choice")
    tapWhenEnabled(add)
    XCTAssertTrue(element("caregiverError", in: app).waitForExistence(timeout: Self.busyTimeout))

    // The connection broke. After a restart the same choice goes on.
    app.terminate()
    let interrupt = try XCTUnwrap(app.launchArguments.firstIndex(of: "-qaInterruptFetch"))
    app.launchArguments[interrupt + 1] = "NO"
    app.launch()
    openSettings("settingsCaregivers", in: app)
    let resume = app.buttons["caregiverResume"]
    XCTAssertTrue(resume.waitForExistence(timeout: Self.busyTimeout), "The join can't go on")
    reach(resume, in: page)
    tapWhenEnabled(resume)
    XCTAssertTrue(
      element("caregiverMemberPeer", in: app).waitForExistence(timeout: Self.busyTimeout))

    goBack(from: "Caregivers", in: app)
    closeSettings(in: app)
    app.showEntries()
    revealRow(timelineRow("Diaper, wet", in: app), in: app)
    revealRow(timelineRow("Sample shared entry", in: app), in: app)

    app.showTop()
    openSettings(in: app)
    waitForSync("1", in: app)
    tapWhenEnabled(app.switches["settingsSyncSwitch"])
    tapWhenEnabled(app.alerts.buttons["Leave"])
    waitForSync("0", in: app)
  }

  /// What sharing means stands above the button that starts it, both on screen.
  @MainActor
  private func read(_ id: String, before button: XCUIElement, in app: XCUIApplication) throws {
    let text = element(id, in: app)
    XCTAssertTrue(text.waitForExistence(timeout: Self.busyTimeout), "\(id) is missing")
    reach(button, in: app.scrollViews.firstMatch)
    XCTAssertTrue(app.frame.contains(text.frame), "\(id) is off screen")
    XCTAssertLessThanOrEqual(text.frame.maxY, button.frame.minY, id)
  }
}
