import XCTest

extension XCUIApplication {
  static let emptyLog = "Nothing here yet. Your first entry starts the day."

  @MainActor
  var timelineList: XCUIElement { collectionViews["timelineList"] }

  /// What scrolls on the open tab: Today is a List, Trends is a scroll view.
  @MainActor
  var journalScroll: XCUIElement { timelineList.exists ? timelineList : scrollViews.firstMatch }

  /// Opens Today at the top: a tap on its selected tab scrolls there.
  @MainActor
  func showTop() {
    let today = tabBars.buttons["Today"]
    if !today.isSelected { today.tap() }
    today.tap()
  }

  /// From the top of Today to its first day line and the entries below.
  @MainActor
  func showEntries() {
    showTop()
    let line = descendants(matching: .any).matching(identifier: "timelineDayLine").firstMatch
    var last: CGFloat?
    for _ in 0..<20 {
      if staticTexts[Self.emptyLog].exists { return }
      let place = line.exists ? line.frame.minY : nil
      let list = timelineList.frame
      if let place, place < list.minY + list.height * 0.35 || place == last { return }
      last = place
      let start = timelineList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      let end = timelineList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
      start.press(
        forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.2)
    }
    XCTFail("No day line below the log buttons")
  }
}
