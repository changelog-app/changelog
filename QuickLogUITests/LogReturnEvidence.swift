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
    try captureRow(app.buttons["logReturnUse"], in: app, name: "log-return-caregivers-light")
    tapWhenEnabled(app.navigationBars["Caregivers"].buttons.firstMatch)
    tapWhenEnabled(app.buttons["settingsAccount"])
    try captureRow(app.buttons["logReturnUse"], in: app, name: "log-return-offer-light")
    tapWhenEnabled(app.buttons["logReturnUse"])
    // The question opens Caregivers by itself.
    let add = app.buttons["caregiverAdd"]
    XCTAssertTrue(add.waitForExistence(timeout: Self.busyTimeout))
    try captureRow(add, in: app, name: "log-return-history-light")
    tapWhenEnabled(add)
    let own = element("caregiverMemberSelf", in: app)
    waitForLabel(own, "Sage (You), Partner · on more than one device", in: app)
    try captureRow(own, in: app, name: "log-return-members-light")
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
    try captureRow(app.buttons["logReturnUse"], in: app, name: "log-return-offer-ax5-light")
    app.terminate()
  }

  @MainActor
  func captureChoiceOfLogs() throws {
    let app = try returnSettings("several")
    tapWhenEnabled(app.buttons["settingsCaregivers"])
    let robin = app.buttons.matching(identifier: "logReturnChoice").element(boundBy: 0)
    try captureRow(robin, in: app, name: "log-return-several-light")
    tapWhenEnabled(robin)
    let loading = element("logReturnLoading", in: app)
    XCTAssertTrue(loading.waitForExistence(timeout: Self.busyTimeout))
    try shoot(app, named: "log-return-loading-light")
    notify_post("com.kivarsha.changelog.qa-drop-return")
    try captureRow(app.buttons["logReturnContinue"], in: app, name: "log-return-paused-light")
    app.terminate()
  }

  @MainActor
  func captureLostLog() throws {
    let app = try returnSettings("lost")
    tapWhenEnabled(app.buttons["settingsAccount"])
    try captureRow(element("logReturnLost", in: app), in: app, name: "log-return-lost-light")
    relaunchAtAX5(app)
    openReturnSettings(in: app)
    tapWhenEnabled(app.buttons["settingsAccount"])
    try captureRow(element("logReturnLost", in: app), in: app, name: "log-return-lost-ax5-light")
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
