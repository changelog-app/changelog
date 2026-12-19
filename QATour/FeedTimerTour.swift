import XCTest

extension ShippedFlowsTests {
  @MainActor
  func feedTimerIsland(_ tour: QATour) {
    // ActivityKit uses the installed app and its normal journal, not the isolated QA journal.
    let fresh = ProcessInfo.processInfo.environment["FRESH_TIMER_SIMULATOR"] == "1"
    tour.step("live-island", capture: fresh) {
      guard fresh else {
        throw QATour.Gap(
          status: .notCovered,
          reason: "Use the fresh simulator created by scripts/qa-tour.sh.")
      }
      let app = tour.app
      let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
      app.launch()
      let stop = app.buttons["stopNursing"]
      try tour.require(app.staticTexts["Nothing here yet. Your first entry starts the day."])
      try tour.press(app.buttons["logNursing"])
      try tour.press(app.buttons["No side"])
      self.allowTimerIfPrompted(on: springboard, timeout: 3)
      try tour.require(stop)
      tour.afterCapture = {
        app.activate()
        if stop.waitForExistence(timeout: 5) { stop.tap() }
      }

      XCUIDevice.shared.press(.home)
      try tour.check(
        springboard.wait(for: .runningForeground, timeout: 10), "Home Screen did not open.")
      let capsule = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.033))
      let expanded = springboard.descendants(matching: .any)
        .matching(identifier: "feedTimerExpanded").firstMatch
      for _ in 0..<3 where !expanded.exists {
        self.allowTimerIfPrompted(on: springboard, timeout: 1)
        capsule.press(forDuration: 1)
        self.allowTimerIfPrompted(on: springboard, timeout: 1)
        if expanded.waitForExistence(timeout: 3) { break }
      }
      try tour.require(expanded)
      try tour.check(
        expanded.label.contains("Feeding") && expanded.frame.midY < springboard.frame.height / 3,
        "Expanded Island did not show the synthetic feed timer.")
    }
  }

  @MainActor
  private func allowTimerIfPrompted(on springboard: XCUIApplication, timeout: TimeInterval) {
    let title = NSPredicate(
      format: "label CONTAINS[c] 'Live Activit' AND label CONTAINS[c] 'Changelog'")
    // SpringBoard can present consent as an alert or inline with the activity.
    let prompt = springboard.descendants(matching: .any).matching(title).firstMatch
    guard prompt.waitForExistence(timeout: timeout) else { return }
    let buttons = springboard.buttons.matching(
      NSPredicate(format: "label IN %@", ["Allow", "Always Allow"]))
    if buttons.count == 1, buttons.firstMatch.isHittable { buttons.firstMatch.tap() }
  }
}
