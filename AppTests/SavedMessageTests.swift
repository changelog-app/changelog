import CoreGraphics
import Foundation
import Testing

@testable import Core

@MainActor
struct SavedMessageTests {
  private typealias Edit = EntryEditSessionTests
  private static let date = EntryEditSessionTests.date

  nonisolated private static let kinds: [CareEvent.Kind] = [
    .bottle(amount: Volume(value: 90, unit: .milliliters)), .diaper(.wet),
    .nursingStart(side: .left), .pump(amount: nil, duration: nil),
    .growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))),
    .note("Example note"),
  ]

  @Test(arguments: kinds)
  func everyNewEntryOffersTheSame(_ kind: CareEvent.Kind) async throws {
    try await Edit.withStore([]) { store, _, _ in
      let event = CareEvent(date: Self.date, kind: kind)
      try #require(await store.save(event))
      let message = try #require(store.message)
      #expect(message.id == event.id && message.kind == .saved)
      #expect(message.undoName == "bannerUndo" && message.canUndo)
      #expect(message.editID == event.id)
      #expect(message.detail?.isEmpty == false)
      #expect("\(message)".contains("Example note") == (kind == .note("Example note")))
      #expect(!message.title.contains("Example") && message.detail?.contains("Example") == false)
      #expect(message.duration == .seconds(8))
      #expect(!message.endsQuietly)
    }
  }

  @Test func stopAndSwitchKeepTheirFeedAndEndQuietly() async throws {
    try await Edit.withStore([]) { store, _, _ in
      let start = CareEvent(date: .now - 600, kind: .nursingStart(side: .left))
      try #require(await store.save(start))
      try #require(await store.save(.nursingSwitch(startID: start.id, side: .right)))
      let switched = try #require(store.message)
      #expect(switched.title == "Switched to right")
      #expect(switched.editID == start.id && switched.endsQuietly && switched.canUndo)
      try #require(await store.save(.nursingStop(startID: start.id)))
      let stopped = try #require(store.message)
      #expect(stopped.editID == start.id && stopped.endsQuietly)
      #expect(await store.undo(stopped))
      #expect(store.summary?.openNursing?.id == start.id)
      #expect(store.message == nil)
    }
  }

  @Test func editOffersBothAndRemovalOnlyUndo() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Edit.withStore([event]) { store, _, _ in
      let before = store.entries
      let changed = Entry.diaper(date: Self.date, kind: .mixed)
      try #require(await store.correct(event.id, replacement: changed, offersUndo: true))
      let edit = try #require(store.message)
      #expect(edit.undoName == "entryUndo" && edit.canUndo && edit.endsQuietly)
      #expect(edit.editID == event.id && edit.duration == .seconds(8))
      #expect(await store.undo(edit))
      #expect(store.entries == before)

      try #require(await store.correct(event.id, replacement: nil))
      let removal = try #require(store.message)
      #expect(removal.title == "Entry removed from Timeline")
      #expect(removal.undoName == "entryUndo" && removal.canUndo && removal.editID == nil)
      #expect(await store.undo(removal))
      #expect(store.entries == before)
    }
  }

  @Test func anEditWithoutUndoIsShorter() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Edit.withStore([event]) { store, _, _ in
      try #require(
        await store.correct(event.id, replacement: .diaper(date: Self.date, kind: .mixed)))
      let message = try #require(store.message)
      #expect(message.undo == nil && message.editID == event.id)
      #expect(message.duration == .seconds(4))
    }
  }

  @Test func theNextSaveReplacesAnOlderRemoval() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Edit.withStore([event]) { store, _, _ in
      try #require(await store.correct(event.id, replacement: nil))
      let removal = try #require(store.message)
      let next = CareEvent(date: Self.date, kind: .diaper(.dirty))
      try #require(await store.save(next))
      let message = try #require(store.message)
      #expect(message.id == next.id && message.undoName == "bannerUndo")
      #expect(message.undo != removal.undo)
    }
  }

  @Test func refusalsSayWhyWithoutButtons() async throws {
    try await Edit.withStore([]) { store, _, _ in
      store.refuse("The feed is still running.")
      let message = try #require(store.message)
      #expect(message.kind == .refused && message.title == "Change not saved")
      #expect(message.detail == "The feed is still running.")
      #expect(message.undo == nil && message.editID == nil && message.duration == .seconds(8))
      let first = message.id
      store.refuse("The feed is still running.")
      #expect(store.message?.id != first, "The time starts again")
      store.show(.alreadySaved, id: UUID())
      #expect(store.message?.title == "Already saved")
    }
  }

  @Test func aFailedSaveIsNoMessage() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = QuickLogStore(
      source: .local(Journal(url: url.appending(path: "events.jsonl")) { _, _ in Data() }),
      widgetPublisher: .discarding)
    await store.refresh()
    #expect(await !store.save(.diaper(.wet)))
    #expect(store.failures.count == 1 && store.message == nil)
  }

  // MARK: Place. The footer's top on the board's phone is 726 pt below the clock.

  private func bottom(_ top: CGFloat?, _ height: CGFloat = 208, footer: CGFloat = 726) -> CGFloat {
    MessagePlace.bottom(
      logButtons: top.map { CGRect(x: 16, y: $0, width: 370, height: height) }, footerTop: footer,
      height: 60)
  }

  @Test func standsRightAboveTheLogButtons() {
    #expect(bottom(530) == 514)
    #expect(bottom(466, 272) == 450, "Five buttons")
    #expect(bottom(300, 144, footer: 430) == 284, "375 x 667, nursing")
  }

  @Test func standsAboveTheBarWithoutLogButtons() {
    #expect(bottom(nil) == 715)
    #expect(bottom(-400) == 715, "Scrolled away")
    #expect(bottom(445) == 715, "Scrolled up: nothing below it in the strip")
    #expect(bottom(448) == 432, "The last one still reaches into the strip")
    #expect(bottom(nil, footer: 650) == 639, "Above Stop and Switch")
  }

  @Test func largestTextWithoutAClearStripStandsLow() {
    let buttons = CGRect(x: 16, y: 120, width: 370, height: 600)
    #expect(MessagePlace.bottom(logButtons: buttons, footerTop: 600, height: 184) == 589)
    let lower = buttons.offsetBy(dx: 0, dy: 100)
    #expect(MessagePlace.bottom(logButtons: lower, footerTop: 600, height: 184) == 204)
  }

  // MARK: Touch

  /// `#expect` can't call a mutating function.
  private final class Touch {
    private var touch = MessageTouch()

    init(on id: UUID) { shows(id, at: .seconds(1)) }
    func shows(_ id: UUID?, at now: Duration) { touch.shows(id, at: now) }
    func begins(at now: Duration) { touch.begins(at: now) }
    func swipes() { touch.swipes() }
    func fires(_ id: UUID, at now: Duration) -> Bool { touch.fires(id, at: now) }
  }

  @Test func onlyATouchThatBeganOnTheShownMessageCounts() {
    let id = UUID()
    let touch = Touch(on: id)
    touch.begins(at: .milliseconds(1100))
    #expect(!touch.fires(id, at: .seconds(2)), "Began while it faded in")
    touch.begins(at: .seconds(2))
    #expect(touch.fires(id, at: .milliseconds(2100)))

    touch.begins(at: .seconds(3))
    let next = UUID()
    touch.shows(next, at: .seconds(3))
    #expect(!touch.fires(id, at: .seconds(4)), "Replaced")
    touch.shows(next, at: .seconds(5))
    #expect(touch.fires(next, at: .milliseconds(3200)), "Shown again is not new")
  }

  @Test func aSwipeFromUndoOnlyDismisses() {
    let id = UUID()
    let touch = Touch(on: id)
    touch.begins(at: .seconds(2))
    touch.swipes()
    #expect(!touch.fires(id, at: .seconds(3)))
    touch.begins(at: .seconds(4))
    #expect(touch.fires(id, at: .seconds(4)))
  }

  @Test func activationWithoutATouchWaitsForTheMessage() {
    let id = UUID()
    let touch = Touch(on: id)
    #expect(!touch.fires(id, at: .milliseconds(1100)))
    #expect(touch.fires(id, at: .milliseconds(1200)))
    touch.shows(nil, at: .seconds(2))
    #expect(!touch.fires(id, at: .seconds(3)))
  }

  @Test func sidewaysAndDownDismiss() {
    let dismisses = MessageTouch.dismisses
    #expect(dismisses(CGSize(width: -60, height: 10), false))
    #expect(dismisses(CGSize(width: 60, height: 10), true))
    #expect(dismisses(CGSize(width: 5, height: 30), false))
    #expect(!dismisses(CGSize(width: 5, height: 30), true), "The text scrolls")
    #expect(!dismisses(CGSize(width: 5, height: -60), false))
    #expect(!dismisses(CGSize(width: 20, height: 0), false))
  }

  @Test func aRefusalWaitsForTheDrawerAndForVoiceOver() {
    var time = RefusalTime()
    for _ in 0..<100 { time.pass(drawerOpen: true, assistiveTechnology: false) }
    for _ in 0..<100 { time.pass(drawerOpen: false, assistiveTechnology: true) }
    for _ in 0..<31 { time.pass(drawerOpen: false, assistiveTechnology: false) }
    #expect(!time.isOver)
    time.pass(drawerOpen: false, assistiveTechnology: false)
    #expect(time.isOver)
  }
}
