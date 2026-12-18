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
    let more = app.tabBars.buttons["More"]
    XCTAssertTrue(more.waitForExistence(timeout: 10))
    more.tap()
    if palette == .night { try assertNightTab("Today", in: app) }
    let account = app.buttons["moreAccount"]
    XCTAssertTrue(account.waitForExistence(timeout: 10))
    account.tap()

    let signIn = element("accountSignIn", in: app)
    let scroll = app.scrollViews.firstMatch
    revealAccountControl(signIn, in: scroll)
    let signInShot = try capture(
      app, scroll: scroll, named: "account-\(mode)-signin", palette: palette)
    signIn.tap()
    let delete = app.buttons["accountDelete"]
    revealAccountControl(delete, in: scroll)
    delete.tap()
    let toggle = app.switches["eraseThisIPhone"]
    let sheet = app.scrollViews.containing(.switch, identifier: "eraseThisIPhone").firstMatch
    revealAccountControl(toggle, in: sheet)
    XCTAssertEqual(toggle.value as? String, "0")
    let deleteShot = try capture(
      app, scroll: sheet, named: "account-\(mode)-delete", palette: palette)
    return [signInShot, deleteShot]
  }

  @MainActor
  private func revealAccountControl(_ control: XCUIElement, in scroll: XCUIElement) {
    XCTAssertTrue(scroll.waitForExistence(timeout: 10))
    for _ in 0..<6 {
      if control.exists, control.isHittable, scroll.frame.contains(control.frame) { return }
      drag(scroll, from: 0.72, to: 0.38)
    }
    XCTFail("Account control not fully visible: \(control)")
  }
}
