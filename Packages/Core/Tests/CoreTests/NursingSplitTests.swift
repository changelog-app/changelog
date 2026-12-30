import Foundation
import Testing

@testable import Core

struct NursingSplitTests {
  private struct Feed {
    let start: CareEvent
    var events: [CareEvent]

    init(_ side: Side?, switches: [(Double, Side)], end: Double) {
      let root = CareEvent(date: at(0), kind: .nursingStart(side: side))
      start = root
      events =
        [root]
        + switches.map {
          CareEvent(date: at($0.0), kind: .nursingSwitch(startID: root.id, side: $0.1))
        } + [CareEvent(date: at(end), kind: .nursingStop(startID: root.id))]
    }

    var entry: TimelineEntry? { Timeline(events: events).entries.first }

    mutating func edit(_ replacement: Entry?, pickingStoredSide: Bool = false) {
      let observed = Timeline.observedIDs(
        for: start.id, in: events, replacingNursingSplit: pickingStoredSide)
      events.append(
        CareEvent(
          kind: .correction(entryID: start.id, replacement: replacement, observed: observed)))
    }
  }

  @Test func repeatedSwitchesBackfillAndSumBySide() throws {
    let feed = Feed(
      nil, switches: [(30, .left), (80, .left), (360, .right), (840, .left)], end: 1080)
    let entry = try #require(feed.entry)
    let split = try #require(entry.nursingSplit)
    #expect(split.stretches.map(\.side) == [.left, .right, .left])
    #expect(split.stretches.map(\.start) == [at(0), at(360), at(840)])
    #expect(split.stretches.map(\.end) == [at(360), at(840), at(1080)])
    #expect(split.leftSeconds == 600)
    #expect(split.rightSeconds == 480)
    #expect(split.totalSeconds == 1080)
    #expect(entry.shownNursingSide == .both)
    #expect(Summary(events: feed.events.dropLast()).openSide == .left)
    let summary = Summary(events: feed.events)
    #expect(summary.lastNursingSplit == split)
    #expect(summary.nextFeedEstimate(intervalMinutes: 120) == .around(at(7200)))
    let snapshot = WidgetSnapshot(summary: summary, generatedAt: at(1200))
    #expect(snapshot.lastFeed?.side == .both)
    #expect(snapshot.marks?.map(\.side) == [.both])
    #expect(snapshot.totals(now: at(1200))?.feeds == 1)
    let encoded = try JSONEncoder().encode(snapshot)
    let keys = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let mark = try #require((keys["marks"] as? [[String: Any]])?.first)
    #expect(Set(mark.keys) == ["date", "kind", "side"])
  }

  @Test func nextSideIsOppositeTheLastOneUsed() {
    func next(_ side: Side?, _ switches: [(Double, Side)] = []) -> Side? {
      Summary(events: Feed(side, switches: switches, end: 600).events).nextNursingSide
    }
    #expect(next(.left) == .right)
    #expect(next(.right) == .left)
    #expect(next(.left, [(300, .right)]) == .left)
    #expect(next(.left, [(200, .right), (400, .left)]) == .right)
    #expect(next(.both) == nil)
    #expect(next(nil) == nil)
    #expect(Summary(events: []).nextNursingSide == nil)
  }

  @Test func foldsShortStretchesWithoutLosingTime() throws {
    let first = Feed(.left, switches: [(9.999, .right)], end: 40)
    #expect(first.entry?.shownNursingSide == .right)
    #expect(first.entry?.nursingSplit == nil)
    var last = Feed(.left, switches: [(30, .right)], end: 39.999)
    #expect(last.entry?.shownNursingSide == .left)
    last.edit(.nursing(start: at(0), end: at(60), side: .right))
    #expect(last.entry?.shownNursingSide == .left)
    #expect(last.entry?.nursingSplit == nil)
    let loneShort = Feed(.left, switches: [(3, .right)], end: 6)
    #expect(loneShort.entry?.shownNursingSide == .left)
    #expect(loneShort.entry?.nursingSplit == nil)
    let joined = Feed(.left, switches: [(10, .right), (15, .left), (20, .right)], end: 30)
    let split = try #require(joined.entry?.nursingSplit)
    #expect(split.stretches.map(\.seconds) == [20, 10])
    let unallocated = Feed(.both, switches: [(30, .right), (60, .left)], end: 90)
    #expect(unallocated.entry?.shownNursingSide == .both)
    #expect(unallocated.entry?.nursingSplit == nil)
  }

  @Test func timeEditsKeepInteriorAndRequireTenSecondsAtBothEnds() throws {
    var feed = Feed(.left, switches: [(30, .right), (60, .left)], end: 90)
    let original = try #require(feed.entry?.nursingSplit)
    #expect(original.acceptsStart(at(20)))
    #expect(!original.acceptsStart(at(20.001)))
    #expect(!original.acceptsStart(at(30)))
    #expect(!original.acceptsStart(at(31)))
    #expect(original.acceptsEnd(at(70)))
    #expect(!original.acceptsEnd(at(69.999)))
    #expect(!original.acceptsEnd(at(60)))
    #expect(!original.acceptsEnd(at(59)))
    let tooLate = Entry.nursing(start: at(21), end: at(90), side: .left)
    #expect(
      CorrectionValidator.validate(
        entryID: feed.start.id, replacement: tooLate, events: feed.events, now: at(150))
        == .nursingSplitStart)
    feed.edit(.nursing(start: at(-10), end: at(105), side: .left))
    let edited = try #require(feed.entry?.nursingSplit)
    #expect(edited == original.adjusting(start: at(-10), end: at(105)))
    #expect(edited.stretches.map(\.seconds) == [40, 30, 45])
  }

  @Test func deleteUndoPickReopenAndLateSwitchConverge() throws {
    var feed = Feed(.left, switches: [(40, .right)], end: 80)
    let edited = Entry.nursing(start: at(-5), end: at(85), side: .right)
    feed.edit(edited)
    let beforeDelete = feed.entry
    feed.edit(nil)
    #expect(feed.entry == nil)
    feed.edit(edited)
    #expect(feed.entry == beforeDelete)
    feed.edit(edited, pickingStoredSide: true)
    #expect(feed.entry?.shownNursingSide == .right)
    #expect(feed.entry?.nursingSplit == nil)
    feed.edit(.nursing(start: at(-10), end: at(85), side: .right))
    #expect(feed.entry?.nursingSplit == nil)
    let otherEdit = CareEvent(
      date: at(130),
      kind: .correction(
        entryID: feed.start.id, replacement: edited,
        observed: Timeline.observedIDs(for: feed.start.id, in: feed.events)))
    feed.edit(.nursing(start: at(-10), end: nil, side: .right))
    let late = CareEvent(date: at(90), kind: .nursingSwitch(startID: feed.start.id, side: .left))
    let stop = CareEvent(date: at(120), kind: .nursingStop(startID: feed.start.id))
    feed.events += [stop, otherEdit, late]
    let entry = try #require(feed.entry)
    #expect(entry.nursingSplit?.stretches.map(\.seconds) == [100, 30])
    #expect(Timeline(events: feed.events.reversed()).entries == [entry])
  }

  @Test(arguments: [Side.left, .both, nil] as [Side?])
  func pickingAnotherSideReplacesTheSplit(side: Side?) {
    var feed = Feed(.left, switches: [(40, .right)], end: 80)
    feed.edit(.nursing(start: at(0), end: at(80), side: side))
    #expect(feed.entry?.shownNursingSide == side)
    #expect(feed.entry?.nursingSplit == nil)
  }

  struct SplitEdit: Sendable {
    var start = 0.0
    var side: Side?
    var picksSide = true
  }

  /// Undo observes everything but the edit it takes back: that edit's side then no longer replaces the switches.
  @Test(arguments: [
    SplitEdit(side: .left), SplitEdit(side: .right), SplitEdit(side: .both), SplitEdit(side: nil),
    SplitEdit(start: -60, side: .right, picksSide: false),
  ])
  func undoOfAnEditRestoresTheSplitInAnyOrder(edit: SplitEdit) throws {
    let feed = Feed(.left, switches: [(40, .right)], end: 80)
    let original = try #require(feed.entry)
    #expect(original.nursingSplit != nil)
    let before = Timeline.observedIDs(for: feed.start.id, in: feed.events)
    let changed = CareEvent(
      date: at(100),
      kind: .correction(
        entryID: feed.start.id,
        replacement: .nursing(start: at(edit.start), end: at(80), side: edit.side),
        observed: Timeline.observedIDs(
          for: feed.start.id, in: feed.events,
          replacingNursingSplit: edit.picksSide && edit.side == .right)),
      hlc: .init(wall: 100_000, counter: 0))
    let edited = try #require(Timeline(events: feed.events + [changed]).entries.first)
    #expect(edited != original)
    #expect((edited.nursingSplit == nil) == edit.picksSide)
    let undo = CareEvent(
      date: at(105),
      kind: .correction(entryID: feed.start.id, replacement: original.value, observed: before),
      hlc: .init(wall: 105_000, counter: 0))
    let events = feed.events + [changed, undo]
    for turn in events.indices {
      let order = Array(events[turn...] + events[..<turn])
      #expect(Timeline(events: order).entries == [original])
      #expect(Timeline(events: order.reversed()).entries == [original])
    }
  }

  @Test func backupAndRestoreKeepTheSplit() async throws {
    var feed = Feed(.right, switches: [(40, .left)], end: 70)
    feed.edit(.nursing(start: at(-10), end: at(90), side: .left))
    let backup = Backup(events: feed.events, volumeUnit: .milliliters, growthUnits: .metric)
    let preview = try Backup.decode(backup.encoded())
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.restore(preview.events) == preview.events.count)
      let events = try await journal.load()
      #expect(Timeline(events: events).entries.first == feed.entry)
    }
  }
}

private func at(_ seconds: Double) -> Date {
  Date(timeIntervalSinceReferenceDate: seconds)
}
