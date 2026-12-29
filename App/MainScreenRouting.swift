import SwiftUI

enum MainPage: Hashable { case today, trends }

/// The selected tab and the one way back to the top of Today.
@Observable @MainActor
final class MainScreenRouting {
  private(set) var page = MainPage.today
  /// Goes up with each request to show the top of Today.
  private(set) var topRequests = 0
  private(set) var animatesTop = false

  func openToday() {
    page = .today
    showTop(animated: false)
  }

  func select(_ next: MainPage) {
    if next == page, next == .today { showTop(animated: true) }
    page = next
  }

  func open(_ url: URL) {
    if url == CareWidgetFile.todayURL { openToday() }
  }

  private func showTop(animated: Bool) {
    animatesTop = animated
    topRequests += 1
  }
}
