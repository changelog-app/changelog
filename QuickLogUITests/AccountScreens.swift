import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureAccount(
    _ palette: Palette, accessibility: Bool = false, increasedContrast: Bool = false
  ) throws {
    let mode =
      increasedContrast ? "contrast-\(palette.rawValue)" : (accessibility ? "ax" : palette.rawValue)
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
    if !increasedContrast {
      add(try capture(app, scroll: scroll, named: "account-\(mode)-signin", palette: palette))
    }
    signIn.tap()
    let delete = app.buttons["accountDelete"]
    revealAccountControl(delete, in: scroll)
    delete.tap()
    let toggle = app.switches["eraseThisIPhone"]
    let sheet = app.scrollViews.containing(.switch, identifier: "eraseThisIPhone").firstMatch
    revealAccountControl(toggle, in: sheet)
    XCTAssertEqual(toggle.value as? String, "0")
    let confirm = app.buttons["confirmAccountDelete"]
    revealAccountControl(confirm, in: sheet)
    XCTAssertEqual(confirm.label, "Delete account")
    XCTAssertTrue(confirm.isHittable)
    add(try capture(app, scroll: sheet, named: "account-\(mode)-delete", palette: palette))
    try assertDeleteAccountInk(confirm, palette: palette)
  }

  @MainActor
  private func assertDeleteAccountInk(_ button: XCUIElement, palette: Palette) throws {
    let shot = button.screenshot()
    let image = try XCTUnwrap(shot.image.cgImage)
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    // Sample the centered text, excluding capsule corners, highlight, and night outline.
    let interior = bounds.insetBy(dx: bounds.width * 0.20, dy: bounds.height * 0.15)
    let pixels = try rgbRows(of: shot, in: interior).joined()
    let ink: Int =
      switch palette {
      case .light: 0xFFFFFF
      case .dark: 0x2A1A06
      case .night: 0xF0AC68
      }
    let matches = pixels.count { pixel in
      [0, 8, 16].allSatisfy { abs(((pixel >> $0) & 255) - ((ink >> $0) & 255)) <= 6 }
    }
    XCTAssertGreaterThan(matches, 12, "No Delete account label ink in \(palette.rawValue)")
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
