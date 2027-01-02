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
    #expect(form(663) == .full)
    #expect(form(662) == .small)
    #expect(form(674, .xLarge) == .small)
    #expect(form(760, .xxLarge) == .full)
    #expect(form(900, .accessibility1) == nil)
    #expect(form(0) == nil)
  }

  /// Nursing frees room on the smallest iPhone: no line may appear there that leaves again with Stop.
  @Test func noLineWhereItNeedsARunningFeed() {
    #expect(form(578) == nil)
    #expect(form(610) == .small)
    #expect(form(673, rows: 3) == nil)
    #expect(form(674, rows: 3) == .small)
  }

  /// Start adds Stop above the bar. The height that picks the line leaves it out.
  @Test func startAndStopKeepTheLine() {
    var space = FooterSpace(page: 778, home: 34)
    #expect(form(space.idleHeight) == nil, "The bar isn't measured yet")
    space.inset = 83
    let idle = form(space.idleHeight)
    space.controls = 76
    #expect(space.footer == 125)
    #expect(idle == .full && form(space.idleHeight) == idle)
    space.controls += 44
    space.offline = 44
    #expect(space.idleHeight == 685)
  }

  /// Another bar takes its room from the free space. Messages stand above all of it.
  @Test func theMeasuredBarSetsTheRoom() {
    let noIndicator = FooterSpace(controls: 76, page: 647, home: 0, inset: 49)
    #expect(noIndicator.idleHeight == 598 && noIndicator.footer == 125)
    let taller = FooterSpace(page: 778, home: 34, inset: 103)
    #expect(taller.idleHeight == 709 && taller.footer == 69)
    #expect(form(taller.idleHeight) == .full)
  }

  @Test func bothFormsKeepTwelvePointsOfAir() {
    #expect(RecentLineForm.full.height(scale: 1) == 98)
    #expect(RecentLineForm.full.room(scale: 1, nursing: false) == 122)
    #expect(RecentLineForm.small.height(scale: 1) == 64)
    #expect(RecentLineForm.small.room(scale: 1, nursing: false) == 88)
    #expect(RecentLineForm.full.label(scale: 3) == 20)
  }

  /// The slot ends `gap` above the log buttons, and the line is drawn around the middle of the slot.
  @Test(arguments: [RecentLineForm.full, .small], [CGFloat(8), 16])
  func whileNursingTheMessageFitsUnderTheLine(_ form: RecentLineForm, gap: CGFloat) {
    for spare: CGFloat in [0, 40] {
      let free = form.room(scale: 1, nursing: true) + spare
      let slot = free - gap
      let middle = slot / 2 + RecentLineForm.offset(gap: gap, nursing: true)
      let half = form.height(scale: 1) / 2
      #expect(middle - half == 12 + spare / 2)
      #expect(free - (middle + half) == 76 + spare / 2)
      #expect(RecentLineForm.offset(gap: gap, nursing: false) == gap / 2)
    }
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
