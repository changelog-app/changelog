import XCTest

extension XCUIApplication {
  static let emptyLog = "Nothing here yet. Your first entry starts the day."

  @MainActor
  var timelineList: XCUIElement { collectionViews["timelineList"] }

  /// The three tabs and + at the bottom of every page.
  @MainActor
  var bottomBar: XCUIElement {
    descendants(matching: .any).matching(identifier: "bottomBar").firstMatch
  }

  /// Where a page starts: below its navigation bar, and below the clock on the three tabs, which have none.
  @MainActor
  var pageTop: CGFloat {
    let bar = navigationBars.firstMatch
    return bar.exists ? bar.frame.maxY : 62
  }

  /// The top of what stands at the bottom of every page: Stop and Switch while a feed runs, else the bar.
  @MainActor
  var dockTop: CGFloat {
    let tray = descendants(matching: .any).matching(identifier: "pinnedTray").firstMatch
    return tray.exists ? tray.frame.minY : bottomBar.frame.minY
  }

  /// A row under the bar counts as hittable, and a tap on it opens a tab. Under a sheet the bar is out of the way.
  @MainActor
  func canTap(_ control: XCUIElement) -> Bool {
    guard control.exists, control.isHittable else { return false }
    let tab = buttons["todayTab"]
    guard tab.exists, tab.isHittable else { return true }
    let dock = dockTop
    return control.frame.midY < dock - 8 || control.frame.minY >= dock
  }

  /// What scrolls on the open tab: Today is a List, Trends is a scroll view.
  @MainActor
  var journalScroll: XCUIElement { timelineList.exists ? timelineList : scrollViews.firstMatch }

  /// Opens Today at the top: a tap on its selected tab scrolls there.
  @MainActor
  func showTop() {
    let today = buttons["todayTab"]
    if !today.isSelected { today.tap() }
    today.tap()
  }

  /// From the top of Today to its newest day and the entries below.
  @MainActor
  func showEntries() {
    showTop()
    let day = descendants(matching: .any).matching(identifier: "timelineDay").firstMatch
    var last: CGFloat?
    for _ in 0..<20 {
      if staticTexts[Self.emptyLog].exists { return }
      let place = day.exists ? day.frame.minY : nil
      let list = timelineList.frame
      if let place, place < list.minY + list.height * 0.35 || place == last { return }
      last = place
      let start = timelineList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      let end = timelineList.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
      start.press(
        forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.2)
    }
    XCTFail("No day below the log buttons")
  }
}
