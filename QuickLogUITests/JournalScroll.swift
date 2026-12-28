import XCTest

extension XCUIApplication {
  @MainActor
  var timelineList: XCUIElement { collectionViews["timelineList"] }

  /// What scrolls on the open tab: Timeline is a List, Today and Trends are scroll views.
  @MainActor
  var journalScroll: XCUIElement { timelineList.exists ? timelineList : scrollViews.firstMatch }
}
