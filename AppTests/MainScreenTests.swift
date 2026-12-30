import Core
import Foundation
import Testing

@MainActor
struct MainScreenTests {
  private func placement(
    nursing: Bool = true, page: MainPage = .today, large: Bool = false, clear: Bool
  ) -> StopPlacement {
    StopPlacement(nursing: nursing, page: page, accessibilitySize: large, slotClear: clear)
  }

  @Test func stopHasOnePlace() {
    for clear in [true, false] {
      #expect(placement(nursing: false, clear: clear) == .hidden)
      #expect(placement(page: .trends, clear: clear) == .accessory)
      #expect(placement(large: true, clear: clear) == .tray)
      #expect(placement(page: .trends, large: true, clear: clear) == .tray)
    }
    #expect(placement(clear: true) == .grid)
    #expect(placement(clear: false) == .accessory)
  }

  /// Down and back up: Stop leaves before the bar touches the slot, and returns once the slot is whole again.
  @Test func stopFollowsTheSlotBothWays() {
    let clearance = ListClearance()
    let owner = UUID()
    clearance.show(CGRect(x: 0, y: 116, width: 402, height: 674))
    clearance.scroll(atTop: false)
    func scrolled(to top: CGFloat) -> StopPlacement {
      clearance.place(slot: CGRect(x: 24, y: top, width: 175, height: 60), owner: owner)
      return placement(clear: clearance.stopSlotClear)
    }
    let stops: [(CGFloat, StopPlacement)] = [
      (513, .grid), (116, .grid), (110, .accessory), (-200, .accessory),
      (110, .accessory), (116, .grid), (513, .grid),
    ]
    for (top, expected) in stops { #expect(scrolled(to: top) == expected, "\(top)") }

    // A footer over the slot, then the slot dropped by the list.
    clearance.show(CGRect(x: 0, y: 116, width: 402, height: 420))
    #expect(!clearance.stopSlotClear)
    clearance.show(CGRect(x: 0, y: 116, width: 402, height: 674))
    #expect(clearance.stopSlotClear)
    clearance.removeSlot(owner: UUID())
    #expect(clearance.stopSlotClear)
    clearance.removeSlot(owner: owner)
    #expect(!clearance.stopSlotClear)
  }

  /// At the top the free space moves the slot out from under a message or the accessory: Stop waits for it.
  @Test func stopStaysAtTheTopWhileTheSpaceSettles() async throws {
    let clearance = ListClearance()
    let owner = UUID()
    let full = CGRect(x: 0, y: 116, width: 402, height: 675)
    let withMessage = CGRect(x: 0, y: 116, width: 402, height: 611)
    func place(_ top: CGFloat) {
      clearance.place(slot: CGRect(x: 24, y: top, width: 175, height: 60), owner: owner)
    }
    #expect(clearance.stopSlotClear, "Launch while nursing shows no accessory first")
    clearance.show(full)
    place(699)
    clearance.show(withMessage)
    #expect(clearance.stopSlotClear)
    place(635)
    #expect(clearance.stopSlotClear)

    clearance.show(full)
    clearance.scroll(atTop: false)
    place(68)
    #expect(!clearance.stopSlotClear)
    clearance.show(CGRect(x: 0, y: 116, width: 402, height: 619))
    place(699)
    #expect(!clearance.stopSlotClear)
    clearance.scroll(atTop: true)
    #expect(clearance.stopSlotClear, "Only the accessory covered it")

    // No free space left: the message keeps covering the slot.
    clearance.show(withMessage)
    for _ in 0..<50 where clearance.stopSlotClear { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!clearance.stopSlotClear)
  }

  /// "Feed started" and the new Stop come together, before the free space gives way.
  @Test func newStopWaitsForTheSpaceToo() async throws {
    let clearance = ListClearance()
    let owner = UUID()
    clearance.show(CGRect(x: 0, y: 116, width: 402, height: 611))
    clearance.place(slot: CGRect(x: 24, y: 699, width: 175, height: 60), owner: owner)
    #expect(clearance.stopSlotClear)
    clearance.place(slot: CGRect(x: 24, y: 635, width: 175, height: 60), owner: owner)
    try await Task.sleep(for: .milliseconds(700))
    #expect(clearance.stopSlotClear)
  }

  @Test func coveredButtonScrollsJustIntoView() {
    let clearance = ListClearance()
    clearance.show(CGRect(x: 0, y: 100, width: 400, height: 500))
    #expect(clearance.distance(to: CGRect(x: 0, y: 80, width: 100, height: 60)) == -20)
    #expect(clearance.distance(to: CGRect(x: 0, y: 570, width: 100, height: 60)) == 30)
    #expect(clearance.distance(to: CGRect(x: 0, y: 300, width: 100, height: 60)) == 0)
  }

  @Test func buttonsEndAboveTheTabBar() {
    var space = FirstScreenSpace()
    #expect(space.rowHeight(accessibilitySize: false) == nil, "Not measured yet")
    space.show(height: 674)
    #expect(space.rowHeight(accessibilitySize: false) == 658)
    #expect(space.rowHeight(accessibilitySize: true) == nil)

    space.show(height: 600)
    #expect(space.rowHeight(accessibilitySize: false) == 584, "A message at the top")

    space.scroll(atTop: false)
    space.show(height: 674)
    #expect(space.rowHeight(accessibilitySize: false) == 584, "The rows being read stay put")
    space.scroll(atTop: true)
    #expect(space.rowHeight(accessibilitySize: false) == 658)
  }

  @Test func everyRouteEndsAtTheTopOfToday() throws {
    for start in [MainPage.today, .trends] {
      let routing = MainScreenRouting()
      routing.select(start)
      var before = routing.topRequests
      routing.openToday()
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
