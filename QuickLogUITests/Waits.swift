import XCTest

/// XCTest's waits sleep a second before their first look, about 35 minutes of a full run (2026-12-25).
/// These look first.
extension XCUIElement {
  @nonobjc func waitForExistence(timeout: TimeInterval) -> Bool {
    poll(timeout) { exists }
  }

  @nonobjc func waitForNonExistence(timeout: TimeInterval) -> Bool {
    poll(timeout) { !exists }
  }

  func wait<Value: Equatable>(
    for property: KeyPath<XCUIElement, Value>, toEqual expected: Value, timeout: TimeInterval
  ) -> Bool {
    // Any other property of a missing element fails the test.
    let canRead = property as AnyKeyPath == \XCUIElement.exists
    return poll(timeout) { (canRead || exists) && self[keyPath: property] == expected }
  }

  private func poll(_ timeout: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    while !done() {
      if Date.now >= deadline { return false }
      _ = XCTWaiter.wait(for: [XCTestExpectation(description: "Next look")], timeout: 0.1)
    }
    return true
  }
}
