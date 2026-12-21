import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testSharingStatusLight() throws {
    try captureSharingStatus(.light)
  }

  @MainActor
  func testSharingStatusNight() throws {
    try captureSharingStatus(.night)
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
  private func captureRow(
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
  func captureCaregivers(_ palette: Palette) throws -> [XCTAttachment] {
    let prefix = "caregiver-\(palette.rawValue)"
    let owner = try openCaregivers(palette, role: "owner")
    let scroll = owner.scrollViews.firstMatch
    let join = owner.buttons["caregiverJoin"]
    XCTAssertTrue(join.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(join))
    XCTAssertTrue(join.isHittable)
    XCTAssertTrue(owner.buttons["caregiverCreate"].isHittable)
    let home = try capture(owner, scroll: scroll, named: "\(prefix)-home", palette: palette)
    for id in ["caregiverCreate", "caregiverSubmit", "caregiverInvite"] {
      let button = owner.buttons[id]
      for _ in 0..<4 where !button.isHittable { drag(scroll, from: 0.72, to: 0.38) }
      tapWhenEnabled(button)
    }
    let code = element("caregiverQR", in: owner)
    XCTAssertTrue(code.waitForExistence(timeout: 10))
    let invite = try captureRow(code, in: owner, name: "\(prefix)-invite", palette: palette)
    XCTAssertTrue(owner.frame.contains(code.frame))

    let refresh = owner.buttons["caregiverRefresh"]
    for _ in 0..<4 where !refresh.isHittable { drag(scroll, from: 0.72, to: 0.38) }
    tapWhenEnabled(refresh)
    let remove = owner.buttons["caregiverRemove"]
    waitForLabel(remove, "Remove Partner", in: owner)
    waitForLabel(element("caregiverMemberSelf", in: owner), "Caregiver (You), Owner", in: owner)
    waitForLabel(element("caregiverMemberPeer", in: owner), "Partner, Partner", in: owner)
    for _ in 0..<4 where !remove.isHittable { drag(scroll, from: 0.38, to: 0.72) }
    XCTAssertTrue(remove.isHittable)
    XCTAssertFalse(code.exists)
    let members = try capture(owner, scroll: scroll, named: "\(prefix)-members", palette: palette)
    owner.terminate()

    let guest = try openCaregivers(palette, role: "join")
    for id in ["caregiverJoin", "caregiverFakeScan", "caregiverSubmit"] {
      tapWhenEnabled(guest.buttons[id])
    }
    XCTAssertTrue(guest.buttons["caregiverAdd"].waitForExistence(timeout: 10))
    XCTAssertTrue(guest.buttons["caregiverArchive"].isHittable)
    let choice = try capture(
      guest, scroll: guest.scrollViews.firstMatch, named: "\(prefix)-choice", palette: palette)
    tapWhenEnabled(guest.buttons["caregiverAdd"])
    let partner = element("caregiverMemberSelf", in: guest)
    waitForLabel(partner, "Partner (You), Partner", in: guest)
    waitForLabel(element("caregiverMemberPeer", in: guest), "Owner, Owner", in: guest)
    XCTAssertTrue(settled(partner))
    XCTAssertFalse(guest.buttons["caregiverRemove"].exists)
    let partnerMembers = try capture(
      guest, scroll: guest.scrollViews.firstMatch, named: "\(prefix)-partner-members",
      palette: palette)
    return [home, invite, members, choice, partnerMembers]
  }

  @MainActor
  private func openCaregivers(
    _ palette: Palette, role: String, extra: [String] = []
  ) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCaregivers", role, "--fake-account-signed-in",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
    tapWhenEnabled(app.buttons["settings"])
    let link = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(link)
    return app
  }
}
