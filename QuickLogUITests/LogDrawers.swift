import XCTest

extension XCUIApplication {
  /// Opens the app on Today. On a fresh simulator the introduction comes first, once. With `-qaJournal` the app starts
  /// behind it.
  @MainActor
  func launchOnToday() {
    launch()
    guard !launchArguments.contains("-qaJournal") else { return }
    let introduction = buttons["firstRunNext"]
    let today = buttons["todayTab"]
    let deadline = Date.now.addingTimeInterval(30)
    while !introduction.exists, !today.exists, Date.now < deadline {
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "App opens")], timeout: 0.2)
    }
    if introduction.exists { leaveFirstRun() }
  }

  /// From the first page of the introduction to Today, without an account and with the units as they are. An erased
  /// iPhone starts there.
  @MainActor
  func leaveFirstRun(endsWith last: String? = nil) {
    let next = buttons["firstRunNext"]
    XCTAssertTrue(next.waitForExistence(timeout: 30), "The introduction did not open")
    tapAtRest(next)
    let skip = buttons["firstRunSkip"].firstMatch
    for page in ["Log with", "How would", "How do you", "Want to"] {
      let heading = descendants(matching: .any).matching(identifier: "firstRunHeading").matching(
        NSPredicate(format: "label BEGINSWITH %@", page)
      ).firstMatch
      XCTAssertTrue(heading.waitForExistence(timeout: 30), "No page \(page)")
      tapAtRest(skip)
    }
    guard let last else {
      XCTAssertTrue(buttons["todayTab"].waitForExistence(timeout: 30), "Today did not open")
      return
    }
    let heading = descendants(matching: .any).matching(identifier: "firstRunHeading").matching(
      NSPredicate(format: "label BEGINSWITH %@", last)
    ).firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 30), "No page \(last)")
  }

  /// A page of the introduction slides in with buttons of its own. An early tap hits nothing, or "Continue" for "Skip".
  @MainActor
  private func tapAtRest(_ button: XCUIElement) {
    var last: CGRect?
    let deadline = Date.now.addingTimeInterval(30)
    while Date.now < deadline {
      let frame = (try? button.snapshot())?.frame
      if let frame, frame == last, button.isHittable { break }
      last = frame
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Page rests")], timeout: 0.2)
    }
    button.tap()
  }

  /// Saves from the open Diaper drawer. It opens on Mixed. `kind`: wet, dirty or mixed.
  @MainActor
  func saveDiaper(_ kind: String) {
    let tile = buttons["diaperKind.\(kind.lowercased())"]
    reachInDrawer(tile)
    if !tile.isSelected { tile.tap() }
    leaveDrawer(with: buttons["saveDiaper"])
  }

  /// Starts from the open Nursing drawer. It opens on the next side, or none before the first feed.
  @MainActor
  func startNursing(_ side: String?) {
    XCTAssertTrue(buttons["startNursing"].waitForExistence(timeout: 30), "Nursing did not open")
    for option in ["Left", "Right", "Both"] {
      let tile = buttons["nursingSide.\(option.lowercased())"]
      // A tap on the selected side clears it.
      guard tile.isSelected != (option == side) else { continue }
      if side != nil, option != side { continue }
      reachInDrawer(tile)
      tile.tap()
    }
    leaveDrawer(with: buttons["startNursing"])
  }

  @MainActor
  private func leaveDrawer(with save: XCUIElement) {
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 30), "\(save) is disabled")
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 30), "The drawer stayed open")
  }

  @MainActor
  private func reachInDrawer(_ control: XCUIElement) {
    XCTAssertTrue(control.waitForExistence(timeout: 30), "\(control) is missing")
    let drawer = scrollViews.containing(.any, identifier: "whenStepper").firstMatch
    if control.wait(for: \.isHittable, toEqual: true, timeout: 3) { return }
    for _ in 0..<5 where !control.isHittable {
      let start = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7))
      let end = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3))
      start.press(forDuration: 0.05, thenDragTo: end)
    }
    XCTAssertTrue(control.isHittable, "\(control) is offscreen")
  }
}
