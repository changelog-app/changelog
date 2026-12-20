import UIKit
import Vision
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
    revealAccountControl(signIn, in: scroll)
    let explanation = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "No name or email")).firstMatch
    XCTAssertTrue(explanation.waitForExistence(timeout: 10))
    XCTAssertLessThanOrEqual(explanation.frame.maxY, signIn.frame.minY)
    shots.append(
      try capture(app, scroll: scroll, named: "account-\(mode)-signin", palette: palette))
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
    revealAccountControl(account, in: app.scrollViews["settingsScroll"])
    account.tap()
    return shots
  }

  @MainActor
  private func captureDeleteSheet(
    in app: XCUIApplication, palette: Palette, accessibility: Bool, increasedContrast: Bool = false
  ) throws -> [XCTAttachment] {
    let mode =
      increasedContrast ? "contrast-\(palette.rawValue)" : (accessibility ? "ax" : palette.rawValue)
    let toggle = app.switches["eraseThisIPhone"]
    let sheet = app.scrollViews.containing(.switch, identifier: "eraseThisIPhone").firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 10))
    XCTAssertEqual(toggle.value as? String, "0")
    let confirm = app.buttons["confirmAccountDelete"]
    if accessibility { revealAccountControl(confirm, in: sheet) }
    checkDeleteControl(confirm, in: sheet)
    try assertDeleteAccountInk(confirm, palette: palette)
    if accessibility { try assertAX5TitleFits(confirm, in: app) }
    var shots = [try capture(app, scroll: sheet, named: "account-\(mode)-delete", palette: palette)]
    if !accessibility && !increasedContrast {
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
  private func assertAX5TitleFits(_ button: XCUIElement, in app: XCUIApplication) throws {
    // Read the whole screen: cropping to the button would hide overflowing text.
    let image = try XCTUnwrap(app.screenshot().image.cgImage)
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = ["en-US"]
    try VNImageRequestHandler(cgImage: image).perform([request])
    let window = app.frame
    let lines = (request.results ?? []).compactMap { observation -> (CGFloat, String)? in
      let box = observation.boundingBox
      let frame = CGRect(
        x: window.minX + box.minX * window.width, y: window.minY + (1 - box.maxY) * window.height,
        width: box.width * window.width, height: box.height * window.height)
      guard button.frame.contains(frame), let text = observation.topCandidates(1).first else {
        return nil
      }
      return (frame.minY, text.string)
    }
    let title = lines.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
    XCTAssertEqual(title, "Delete account", "Full AX5 title must render inside the button")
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
  func captureIncreasedContrastDelete(_ palette: Palette) throws -> [XCTAttachment] {
    let app = try launchOnFreshSimulator(
      palette, arguments: ["-qaJournal", UUID().uuidString, "--fake-account-signed-in"],
      gate: "QUICK_LOG_INCREASED_CONTRAST")
    defer { app.terminate() }
    let probe = app.descendants(matching: .any).matching(identifier: "qaProbe")
      .matching(NSPredicate(format: "value CONTAINS %@", "contrast=true")).firstMatch
    XCTAssertTrue(probe.waitForExistence(timeout: 10))
    let gear = app.buttons["settings"]
    XCTAssertTrue(gear.waitForExistence(timeout: 10))
    gear.tap()
    let account = app.buttons["settingsAccount"]
    XCTAssertTrue(account.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    account.tap()
    let delete = app.buttons["accountDelete"]
    revealAccountControl(delete, in: app.scrollViews.firstMatch)
    delete.tap()
    return try captureDeleteSheet(
      in: app, palette: palette, accessibility: false, increasedContrast: true)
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
