import XCTest

extension QuickLogScreenshotTests {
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
      tapWhenEnabled(owner.buttons[id])
    }
    let code = element("caregiverQR", in: owner)
    XCTAssertTrue(code.waitForExistence(timeout: 10))
    XCTAssertTrue(settled(code))
    XCTAssertTrue(owner.frame.contains(code.frame))
    let invite = try capture(owner, scroll: scroll, named: "\(prefix)-invite", palette: palette)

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
  private func openCaregivers(_ palette: Palette, role: String) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      palette,
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaCaregivers", role, "--fake-account-signed-in",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ])
    tapWhenEnabled(app.buttons["settings"])
    let link = app.buttons["settingsCaregivers"]
    for _ in 0..<4 where !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
    tapWhenEnabled(link)
    return app
  }
}
