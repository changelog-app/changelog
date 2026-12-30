import UIKit
import XCTest
import notify

extension QuickLogScreenshotTests {
  @MainActor
  func testLogReturn() throws {
    try captureReturnToOneLog()
    try captureLargeOffer()
    try captureChoiceOfLogs()
    try captureLostLog()
  }

  /// From the offer over the history question to the members, all without a code.
  @MainActor
  func captureReturnToOneLog() throws {
    let app = try returnSettings("offer")
    tapWhenEnabled(app.buttons["settingsCaregivers"])
    XCTAssertTrue(app.buttons["caregiverJoin"].waitForExistence(timeout: Self.busyTimeout))
    try shootReturnRow(app.buttons["logReturnUse"], in: app, name: "log-return-caregivers-light")
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsAccount"])
    try shootReturnRow(app.buttons["logReturnUse"], in: app, name: "log-return-offer-light")
    tapWhenEnabled(app.buttons["logReturnUse"])
    // The question opens Caregivers by itself.
    let add = app.buttons["caregiverAdd"]
    XCTAssertTrue(add.waitForExistence(timeout: Self.busyTimeout))
    try shootReturnRow(add, in: app, name: "log-return-history-light")
    tapWhenEnabled(add)
    let own = element("caregiverMemberSelf", in: app)
    let label = "Sage (You), Partner · on more than one device"
    XCTAssertTrue(
      own.wait(for: \.label, toEqual: label, timeout: Self.busyTimeout), "Saw \(own.label)")
    try shootReturnRow(own, in: app, name: "log-return-members-light")
    app.terminate()
  }

  @MainActor
  func captureLargeOffer() throws {
    let app = try returnSettings(
      "offer",
      extra: [
        Self.contentSizeArgument, UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
      ])
    tapWhenEnabled(app.buttons["settingsAccount"])
    try shootReturnRow(app.buttons["logReturnUse"], in: app, name: "log-return-offer-ax5-light")
    app.terminate()
  }

  @MainActor
  func captureChoiceOfLogs() throws {
    let app = try returnSettings("several")
    tapWhenEnabled(app.buttons["settingsCaregivers"])
    let robin = app.buttons.matching(identifier: "logReturnChoice").element(boundBy: 0)
    try shootReturnRow(robin, in: app, name: "log-return-several-light")
    tapWhenEnabled(robin)
    let loading = element("logReturnLoading", in: app)
    XCTAssertTrue(loading.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "log-return-loading-light")
    notify_post("com.kivarsha.changelog.qa-drop-return")
    try shootReturnRow(app.buttons["logReturnContinue"], in: app, name: "log-return-paused-light")
    app.terminate()
  }

  @MainActor
  func captureLostLog() throws {
    let app = try returnSettings("lost")
    tapWhenEnabled(app.buttons["settingsAccount"])
    try shootReturnRow(element("logReturnLost", in: app), in: app, name: "log-return-lost-light")
    relaunchAtAX5(app)
    openReturnSettings(in: app)
    tapWhenEnabled(app.buttons["settingsAccount"])
    try shootReturnRow(
      element("logReturnLost", in: app), in: app, name: "log-return-lost-ax5-light")
  }

  /// Takes the page once the whole row is at rest between the navigation bar and the bottom edge.
  @MainActor
  private func shootReturnRow(
    _ row: XCUIElement, in app: XCUIApplication, name: String
  ) throws {
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout), name)
    restReturnRow(row)
    let top = app.navigationBars.firstMatch.frame.maxY
    let bottom = app.frame.maxY
    for _ in 0..<4 where row.frame.minY < top { dragReturnPage(app, from: 0.35, to: 0.6) }
    for _ in 0..<4 where row.frame.maxY > bottom { dragReturnPage(app, from: 0.7, to: 0.45) }
    if row.elementType == .button { XCTAssertTrue(row.isHittable, name) }
    XCTAssertGreaterThanOrEqual(row.frame.minY, top, name)
    XCTAssertLessThanOrEqual(row.frame.maxY, bottom, name)
    try shoot(app, named: name)
  }

  @MainActor
  private func restReturnRow(_ row: XCUIElement) {
    var last = CGRect.null
    let deadline = Date.now.addingTimeInterval(Self.busyTimeout)
    while Date.now < deadline {
      let now = row.frame
      if !now.isEmpty, now == last { return }
      last = now
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Row rests")], timeout: 0.2)
    }
    XCTFail("\(row.identifier) never came to rest")
  }

  @MainActor
  private func dragReturnPage(_ app: XCUIApplication, from startY: CGFloat, to endY: CGFloat) {
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  @MainActor
  private func returnSettings(_ state: String, extra: [String] = []) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaLogReturn", state, "--fake-account-signed-in",
        "-qaNow", "2026-01-05T15:00", "-qaSharingStatus", "synced",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extra)
    openReturnSettings(in: app)
    return app
  }

  @MainActor
  private func openReturnSettings(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["settings"])
    let link = app.buttons["settingsAccount"]
    for _ in 0..<6 where !link.isHittable { app.scrollViews["settingsScroll"].swipeUp() }
  }
}
