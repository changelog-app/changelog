import SwiftUI
import Testing

struct RecentLineFormTests {
  private func form(
    _ height: CGFloat = 674, rows: Int = 2, _ size: DynamicTypeSize = .large
  ) -> RecentLineForm? {
    RecentLineForm(height: height, buttonRows: rows, typeSize: size)
  }

  @Test func screenButtonsAndTextPickTheSize() {
    #expect(form() == .full)
    #expect(form(rows: 1) == .full)
    #expect(form(rows: 3) == .small)
    #expect(form(760, rows: 3) == .small)
    #expect(form(640) == .small)
    #expect(form(674, .xLarge) == .small)
    #expect(form(760, .xxLarge) == .full)
    #expect(form(900, .accessibility1) == nil)
    #expect(form(0) == nil)
  }

  @Test func bothFormsKeepTwelvePointsOfAir() {
    #expect(RecentLineForm.full.height(scale: 1) == 98)
    #expect(RecentLineForm.full.room(scale: 1) == 122)
    #expect(RecentLineForm.small.height(scale: 1) == 64)
    #expect(RecentLineForm.small.room(scale: 1) == 88)
    #expect(RecentLineForm.full.label(scale: 3) == 20)
  }

  @Test func shownFollowsTheSpaceWithEightPointsToReturn() {
    var space = RecentLineSpace()
    space.measure(free: 129, room: 122)
    space.settle()
    #expect(!space.isShown)
    space.measure(free: 130, room: 122)
    #expect(!space.isShown, "Waits until the layout is still")
    space.settle()
    #expect(space.isDrawn)
    space.measure(free: 122, room: 122)
    #expect(space.isDrawn)
    space.measure(free: 121, room: 122)
    #expect(!space.isShown && !space.isDrawn)
  }

  @Test func nothingChangesWhileScrolled() {
    var space = RecentLineSpace()
    space.scroll(atTop: false)
    space.measure(free: 200, room: 122)
    space.settle()
    #expect(!space.isShown)
    space.scroll(atTop: true)
    space.settle()
    #expect(space.isShown)
    space.scroll(atTop: false)
    space.measure(free: 40, room: 122)
    #expect(space.isShown && !space.isDrawn, "The day below keeps its height")
    space.scroll(atTop: true)
    #expect(!space.isShown)
  }

  @Test func noFormGivesTheDayItsLineAtOnce() {
    var space = RecentLineSpace()
    space.measure(free: 200, room: 122)
    space.settle()
    space.scroll(atTop: false)
    space.measure(free: 200, room: nil)
    #expect(!space.isShown)
  }
}
