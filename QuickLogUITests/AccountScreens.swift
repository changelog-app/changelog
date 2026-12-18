import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureAccount(_ palette: Palette, accessibility: Bool = false) throws -> [XCTAttachment] {
    let mode = accessibility ? "ax" : palette.rawValue
    var arguments = [
      "-qaJournal", UUID().uuidString, "--fake-account-signed-out",
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    if accessibility {
      arguments += [
        "-UIPreferredContentSizeCategoryName",
        UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ]
    }
    let app = try launchOnFreshSimulator(palette, arguments: arguments)
    if accessibility {
      let ax5 = app.descendants(matching: .any).matching(identifier: "qaProbe")
        .matching(NSPredicate(format: "value CONTAINS %@", "ax5=true")).firstMatch
      XCTAssertTrue(ax5.waitForExistence(timeout: 10))
    }
    var shots = try openSignedOutAccount(in: app, palette: palette, accessibility: accessibility)

    let signIn = element("accountSignIn", in: app)
    let scroll = app.scrollViews.firstMatch
    XCTAssertTrue(element("accountStatus", in: app).waitForExistence(timeout: 10))
    XCTAssertEqual(element("accountStatus", in: app).label, "Not signed in")
    shots.append(
      try capture(app, scroll: scroll, named: "account-\(mode)-signin", palette: palette))
    revealAccountControl(signIn, in: scroll)
    signIn.tap()
    let delete = app.buttons["accountDelete"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    if !accessibility {
      XCTAssertEqual(element("accountStatus", in: app).label, "Signed in with Apple")
      shots.append(
        try capture(app, scroll: scroll, named: "account-\(mode)-signed-in", palette: palette))
    }
    revealAccountControl(delete, in: scroll)
    delete.tap()
    shots += try captureDeleteSheet(in: app, palette: palette, accessibility: accessibility)
    return shots
  }

  @MainActor
  private func openSignedOutAccount(
    in app: XCUIApplication, palette: Palette, accessibility: Bool
  ) throws -> [XCTAttachment] {
    var shots: [XCTAttachment] = []
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    if !accessibility {
      XCTAssertEqual(
        app.tabBars.buttons.allElementsBoundByIndex.map(\.label), ["Today", "Timeline", "Growth"])
      if palette == .night { try assertNightTab("Timeline", in: app) }
      shots.append(
        try capture(
          app, scroll: app.scrollViews.firstMatch, named: "account-\(palette.rawValue)-tabs",
          palette: palette))
    }
    gear.tap()
    let account = app.buttons["settingsAccount"]
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    XCTAssertTrue(account.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    XCTAssertEqual(account.value as? String, "Not signed in")
    if !accessibility {
      XCTAssertTrue(app.buttons["settingsCaregivers"].isHittable)
      shots.append(
        try capture(
          app, scroll: app.scrollViews["settingsScroll"],
          named: "account-\(palette.rawValue)-settings",
          palette: palette))
    }
    account.tap()
    return shots
  }

  @MainActor
  private func captureDeleteSheet(
    in app: XCUIApplication, palette: Palette, accessibility: Bool
  ) throws -> [XCTAttachment] {
    let mode = accessibility ? "ax" : palette.rawValue
    let toggle = app.switches["eraseThisIPhone"]
    let sheet = app.scrollViews.containing(.switch, identifier: "eraseThisIPhone").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    XCTAssertEqual(toggle.value as? String, "0")
    var shots = [try capture(app, scroll: sheet, named: "account-\(mode)-delete", palette: palette)]
    let confirm = app.buttons["confirmAccountDelete"]
    checkDeleteControl(confirm, in: sheet)
    if !accessibility {
      revealAccountControl(toggle, in: sheet)
      toggle.tap()
      XCTAssertEqual(toggle.value as? String, "1")
      XCTAssertEqual(confirm.label, "Delete account and erase journal")
      shots.append(
        try capture(app, scroll: sheet, named: "account-\(mode)-delete-erase", palette: palette))
    }
    return shots
  }

  @MainActor
  func checkIncreasedContrastDelete() throws {
    let app = try launchOnFreshSimulator(
      .light, arguments: ["-qaJournal", UUID().uuidString, "--fake-account-signed-in"],
      gate: "QUICK_LOG_INCREASED_CONTRAST")
    defer { app.terminate() }
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    gear.tap()
    let account = app.buttons["settingsAccount"]
    XCTAssertTrue(account.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    account.tap()
    let delete = app.buttons["accountDelete"]
    revealAccountControl(delete, in: app.scrollViews.firstMatch)
    delete.tap()
    checkDeleteControl(app.buttons["confirmAccountDelete"], in: app.scrollViews.firstMatch)
  }

  @MainActor
  private func checkDeleteControl(_ confirm: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    for _ in 0..<8 where !confirm.isHittable { drag(scroll, from: 0.72, to: 0.38) }
    XCTAssertEqual(confirm.label, "Delete account")
    XCTAssertTrue(confirm.isHittable)
  }

  @MainActor
  private func revealAccountControl(_ control: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    for _ in 0..<12 {
      if control.exists, control.isHittable, scroll.frame.contains(control.frame) { return }
      drag(scroll, from: 0.72, to: 0.38)
    }
    XCTFail("Account control not fully visible: \(control)")
  }
}
