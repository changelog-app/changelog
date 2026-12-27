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
    // Any other property of a missing element fails the test, and so does hittability while it still moves.
    let canRead = property as AnyKeyPath == \XCUIElement.exists
    let needsRest = property as AnyKeyPath == \XCUIElement.isHittable
    var last: CGRect?
    return poll(timeout) {
      guard canRead || exists else {
        last = nil
        return false
      }
      if needsRest {
        let now = frame
        defer { last = now }
        guard !now.isEmpty, now == last else { return false }
      }
      return self[keyPath: property] == expected
    }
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
