import Core
import Foundation
import Testing

@MainActor
struct MainScreenTests {
  @Test func stopStandsAboveTheBarOnAllTabs() {
    for page in MainPage.allCases {
      for large in [true, false] {
        #expect(PinnedStop(nursing: false, page: page, accessibilitySize: large) == nil)
        let stop = PinnedStop(nursing: true, page: page, accessibilitySize: large)
        #expect(stop?.isStacked == large)
        #expect(stop?.hasRing == (page == .today))
      }
    }
  }

  @Test func coveredButtonScrollsJustIntoView() {
    let clearance = ListClearance()
    clearance.show(CGRect(x: 0, y: 100, width: 400, height: 500))
    #expect(clearance.distance(to: CGRect(x: 0, y: 80, width: 100, height: 60)) == -20)
    #expect(clearance.distance(to: CGRect(x: 0, y: 570, width: 100, height: 60)) == 30)
    #expect(clearance.distance(to: CGRect(x: 0, y: 300, width: 100, height: 60)) == 0)
  }

  @Test func logButtonsKeepTheirFrameAcrossPages() {
    let clearance = ListClearance()
    clearance.restoreLogButtons()
    #expect(clearance.logButtons == nil, "Not measured yet")
    let frame = CGRect(x: 16, y: 615, width: 370, height: 76)
    clearance.showLogButtons(frame)
    clearance.hideLogButtons()
    #expect(clearance.logButtons == nil)
    clearance.restoreLogButtons()
    #expect(clearance.logButtons == frame)
    let moved = frame.offsetBy(dx: 0, dy: -40)
    clearance.hideLogButtons()
    clearance.showLogButtons(moved)
    clearance.restoreLogButtons()
    #expect(clearance.logButtons == moved, "An old frame replaced the new one")
  }

  @Test func buttonsEndAboveTheFooter() {
    var space = FirstScreenSpace()
    #expect(space.rowHeight(accessibilitySize: false) == nil, "Not measured yet")
    space.show(height: 674)
    #expect(space.rowHeight(accessibilitySize: false) == 665)
    #expect(space.rowHeight(accessibilitySize: true) == nil)

    space.show(height: 600)
    #expect(space.rowHeight(accessibilitySize: false) == 591, "A message at the top")

    space.scroll(atTop: false)
    space.show(height: 674)
    #expect(space.rowHeight(accessibilitySize: false) == 591, "The rows being read stay put")
    space.scroll(atTop: true)
    #expect(space.rowHeight(accessibilitySize: false) == 665)
  }

  @Test func everyRouteEndsAtTheTopOfToday() throws {
    for start in MainPage.allCases {
      let routing = MainScreenRouting()
      routing.select(start)
      var before = routing.topRequests
      routing.open(.today)
      #expect(routing.page == .today && routing.topRequests == before + 1)
      #expect(!routing.animatesTop)

      routing.select(start)
      before = routing.topRequests
      routing.open(CareWidgetFile.todayURL)
      #expect(routing.page == .today && routing.topRequests == before + 1)
    }
  }

  @Test func onlyReselectingTodayScrolls() throws {
    let routing = MainScreenRouting()
    routing.select(.trends)
    routing.select(.trends)
    routing.select(.today)
    #expect(routing.topRequests == 0, "Coming back from Trends keeps the position")
    routing.select(.today)
    #expect(routing.topRequests == 1 && routing.animatesTop)

    routing.select(.trends)
    routing.open(try #require(URL(string: "changelog://unknown")))
    #expect(routing.page == .trends && routing.topRequests == 1)
  }

  @Test func plusAsksOnceAndStaysOnThePage() {
    for page in MainPage.allCases {
      let routing = MainScreenRouting()
      routing.choose(.page(page))
      let (top, visits) = (routing.topRequests, routing.settingsVisits)
      routing.choose(.add)
      #expect(routing.addRequests.isEmpty, "The log isn't ready, or it is being erased")
      routing.canAdd = true
      routing.choose(.add)
      #expect(routing.addRequests == [page: 1] && routing.page == page)
      #expect(routing.topRequests == top && routing.settingsVisits == visits)
      #expect(routing.settings.number == 0 && routing.sheetCloses == 0)
    }
  }

  @Test func logOnSettingsOutlivesALink() {
    let routing = MainScreenRouting()
    routing.choose(.page(.settings))
    routing.settingsLogOpen = true
    routing.open(.settings(.caregivers))
    #expect(routing.page == .settings && routing.settings.link == .settings(.caregivers))
    routing.open(.today)
    #expect(routing.page == .today && routing.sheetCloses == 0)

    routing.settingsLogOpen = false
    routing.choose(.page(.settings))
    routing.open(.today)
    #expect(routing.sheetCloses == 1, "Another sheet of Settings closes")
  }

  @Test func newestLinkWaitsWhileBusyAndOpensOnce() {
    let routing = MainScreenRouting()
    routing.settingsBusy = true
    routing.logBusy = true
    routing.open(.today)
    routing.open(.settings(.account))
    routing.open(.settings(.caregivers))
    #expect(routing.page == .today && routing.settings.number == 0)
    routing.settingsBusy = false
    #expect(routing.settings.number == 0, "The log is still being replaced")
    routing.logBusy = false
    #expect(routing.page == .settings && routing.settings.number == 1)
    #expect(routing.settings.link == .settings(.caregivers))
    #expect(routing.topRequests == 0, "The older links are gone")

    routing.select(.trends)
    routing.logBusy = true
    routing.logBusy = false
    #expect(routing.page == .trends && routing.settings.number == 1)
  }

  @Test func firstRunAfterDeletingTheAccountLeavesNothingBusy() {
    let routing = MainScreenRouting()
    routing.open(.settings(.account))
    routing.settingsBusy = true
    routing.open(.estimate)
    routing.startOver()
    #expect(routing.page == .today && routing.settings.link == nil)

    routing.open(.settings(.caregivers))
    #expect(routing.page == .settings)
  }

  @Test func onlyALinkStartsSettingsAgain() {
    let routing = MainScreenRouting()
    routing.open(.estimate)
    for page in [MainPage.today, .settings, .settings] { routing.select(page) }
    #expect(routing.settings.number == 1 && routing.sheetCloses == 0)
    routing.open(.today)
    #expect(routing.settings.number == 1 && routing.sheetCloses == 1)
    routing.open(.today)
    #expect(routing.sheetCloses == 1, "No sheet of Today closes")
  }

  /// The question about reports waits for one.
  @Test func onlyATapOnItsTabVisitsSettings() {
    let routing = MainScreenRouting()
    for link in [MainLink.estimate, .settings(.account), .today] { routing.open(link) }
    for page in [MainPage.trends, .today] { routing.select(page) }
    #expect(routing.settingsVisits == 0)
    for page in [MainPage.settings, .settings] { routing.select(page) }
    #expect(routing.settingsVisits == 1, "A second tap stays there")
  }

  @Test func diaperBandCopy() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(LastDiaperBand.Copy(diaper: nil, now: now, author: nil) == nil)
    let diaper = CareEvent(date: now - (8 * 60 + 50) * 60, kind: .diaper(.wet))
    let own = try #require(LastDiaperBand.Copy(diaper: diaper, now: now, author: nil))
    #expect(own.age == "8h 50min ago")
    #expect(own.detail == "Wet")
    #expect(own.spoken == "Diaper, wet, 8 hours 50 minutes ago")
    let shared = try #require(LastDiaperBand.Copy(diaper: diaper, now: now, author: "Sage"))
    #expect(shared.detail == "Wet · by Sage")
    #expect(shared.spoken == "Diaper, wet, 8 hours 50 minutes ago, by Sage.")
  }
}
