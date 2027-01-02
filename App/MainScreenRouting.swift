import SwiftUI

enum MainPage: Hashable, CaseIterable { case today, trends, settings }

/// What a tap on the bar asks for. + is a request, never a page.
enum MainTab: Hashable {
  case page(MainPage)
  case add
}

/// Names the place it opens. A tap on a tab goes back to where that tab was left.
enum MainLink: Equatable {
  case today
  /// The switch for the next feed estimate, on Settings itself.
  case estimate
  /// A page behind Settings.
  case settings(SettingsSyncSetup.Destination)
}

/// The selected tab, the links that change it, and the one way back to the top of Today.
@Observable @MainActor
final class MainScreenRouting {
  private(set) var page = MainPage.today
  /// Goes up with each request to show the top of Today.
  private(set) var topRequests = 0
  private(set) var animatesTop = false
  /// Goes up with each tap on +, for the page it was tapped on: a hidden page hears of a change only when it shows.
  private(set) var addRequests: [MainPage: Int] = [:]
  /// The log is ready, and nothing erases it.
  var canAdd = false
  /// Log is open from + on Settings. It and its input stay when a link changes the page underneath.
  var settingsLogOpen = false
  /// The removal whose Undo VoiceOver moves to: no row is left.
  var undoFocus: UUID?
  /// What Settings opened at, and a new number for each time a link opened it: the stack starts again there.
  private(set) var settings: (link: MainLink?, number: Int) = (nil, 0)
  private(set) var linksOpened = 0
  /// Goes up with each tap on the tab of Settings. A link leads there for something else.
  private(set) var settingsVisits = 0
  /// Goes up when a link leaves Settings: the sheets of its pages have to close.
  private(set) var sheetCloses = 0
  /// The newest link, while something runs that it must not interrupt.
  private(set) var waiting: MainLink?
  /// The log is being replaced or erased.
  var logBusy = false {
    didSet { deliver() }
  }
  /// A backup or account action runs on a page of Settings.
  var settingsBusy = false {
    didSet { deliver() }
  }
  var isBusy: Bool { logBusy || settingsBusy }

  func select(_ next: MainPage) {
    if next == page, next == .today { showTop(animated: true) }
    if next == .trends, page != .trends {
      AppReports.shared.use(.trends)
      AppReports.shared.begin(.trendsOpen)
    }
    if next == .settings, page != .settings { settingsVisits += 1 }
    page = next
  }

  func choose(_ tab: MainTab) {
    switch tab {
    case .page(let page): select(page)
    case .add: add()
    }
  }

  private func add() {
    guard canAdd else { return }
    AppReports.shared.use(.plus)
    AppReports.shared.begin(.drawerOpen)
    addRequests[page, default: 0] += 1
  }

  func open(_ link: MainLink) {
    waiting = link
    deliver()
  }

  func open(_ url: URL) {
    guard url == CareWidgetFile.todayURL else { return }
    AppReports.shared.use(.widget)
    open(.today)
  }

  /// The first run replaced the pages, maybe in the middle of an account action that can't report its end anymore.
  func startOver() {
    waiting = nil
    settings = (nil, settings.number + 1)
    page = .today
    settingsBusy = false
  }

  private func deliver() {
    guard !isBusy, let link = waiting else { return }
    waiting = nil
    linksOpened += 1
    if link == .today {
      if page == .settings, !settingsLogOpen { sheetCloses += 1 }
      page = .today
      showTop(animated: false)
    } else {
      settings = (link, settings.number + 1)
      page = .settings
    }
  }

  private func showTop(animated: Bool) {
    animatesTop = animated
    topRequests += 1
  }
}
