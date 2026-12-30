import Foundation
import Testing

@testable import Core

/// Undo after an edit in the drawer brings back exactly the old entry.
@MainActor
struct EntryEditUndoTests {
  private typealias Edit = EntryEditSessionTests
  nonisolated private static let date = EntryEditSessionTests.date

  @Test(arguments: EntryEditSessionTests.kinds)
  func undoBringsBackEachKind(_ kind: CareEvent.Kind) async throws {
    let event = CareEvent(date: Self.date + 0.25, kind: kind)
    let clock = QuickLogUndoTests.ManualClock()
    try await Edit.withStore([event], clock: clock) { store, journal, _ in
      let before = store.entries
      let session = try Edit.open(event.id, in: store)
      Edit.change(&session.draft)
      let changed = session.draft.replacement
      await session.close()
      #expect(store.entries.map(\.value) == [changed])
      clock.now = .milliseconds(7900)
      #expect(await store.undo())
      #expect(store.entries == before)
      #expect(try await journal.load().count == 3)
    }
  }

  @Test func undoIsGoneAfterEightSeconds() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    let clock = QuickLogUndoTests.ManualClock()
    try await Edit.withStore([event], clock: clock) { store, _, _ in
      let session = try Edit.open(event.id, in: store)
      session.draft.diaper = .mixed
      await session.close()
      clock.now = .seconds(8)
      #expect(store.undoEntry == nil)
      #expect(await !store.undo())
      #expect(store.entries.map(\.value) == [session.draft.replacement])
    }
  }

  enum SplitEdit: CaseIterable { case left, right, both, none, movedStart, reopened }

  @Test(arguments: SplitEdit.allCases)
  func undoBringsBackTheSplit(_ edit: SplitEdit) async throws {
    let start = CareEvent(date: Self.date, kind: .nursingStart(side: .left))
    let events = [
      start,
      CareEvent(date: Self.date + 600, kind: .nursingSwitch(startID: start.id, side: .right)),
      CareEvent(date: Self.date + 1080, kind: .nursingStop(startID: start.id)),
    ]
    try await Edit.withStore(events) { store, _, _ in
      let before = try #require(store.entries.first)
      #expect(before.nursingSplit?.stretches.count == 2)
      let session = try Edit.open(start.id, in: store)
      switch edit {
      case .left: session.draft.tapSide(.left)
      case .right: session.draft.tapSide(.right)
      case .both: session.draft.chooseSide(.side(.both))
      case .none: session.draft.tapSide(.both)
      case .movedStart: session.draft.date -= 60
      case .reopened: session.draft.setRunning(true, now: .now)
      }
      #expect(session.issue == nil)
      await session.close()
      let after = try #require(store.entries.first)
      #expect((after.nursingSplit != nil) == (edit == .movedStart))
      let sides: [SplitEdit: Side] = [
        .left: .left, .right: .right, .both: .both, .movedStart: .both, .reopened: .right,
      ]
      #expect(after.shownNursingSide == sides[edit])
      #expect(await store.undo())
      #expect(store.entries == [before])
      #expect(store.entries.first?.nursingSplit == before.nursingSplit)
    }
  }

  enum RunningEdit: CaseIterable { case start, side, ended }

  @Test(arguments: RunningEdit.allCases, [true, false])
  func aRunningFeedGoesOnAfterUndo(_ edit: RunningEdit, switched: Bool) async throws {
    let start = CareEvent(date: Self.date, kind: .nursingStart(side: .left))
    let change = CareEvent(
      date: Self.date + 600, kind: .nursingSwitch(startID: start.id, side: .right))
    let stop = CareEvent(date: Self.date + 1200, kind: .nursingStop(startID: start.id))
    let events = switched ? [start, change] : [start]
    let expected = Timeline(events: events + [stop]).entries
    try await Edit.withStore(events) { store, _, _ in
      let before = store.entries
      let session = try Edit.open(start.id, in: store)
      switch edit {
      case .start: session.draft.date -= 60
      case .side: session.draft.tapSide(switched ? .left : .right)
      case .ended: session.draft.setRunning(false, now: Self.date + 900)
      }
      await session.close()
      #expect(store.entries != before)
      #expect((store.summary?.openNursing == nil) == (edit == .ended))
      #expect(await store.undo())
      #expect(store.entries == before)
      #expect(store.summary?.openNursing?.id == start.id)
      #expect(await store.save(stop))
      #expect(store.entries == expected)
      #expect(store.entries.first?.nursingSplit == expected.first?.nursingSplit)
    }
  }

  @Test func anAmountAddedToAnOldPumpKeepsThePartnersTime() async throws {
    let start = CareEvent(date: Self.date - 900, kind: .pumpStart)
    let stop = CareEvent(date: Self.date, kind: .pumpStop(startID: start.id))
    try await Edit.withStore([start, stop]) { store, journal, _ in
      let before = store.entries
      let id = try #require(before.first?.id)
      let session = try Edit.open(id, in: store)
      session.draft.amount.setText("70", locale: .current)
      await session.close()
      #expect(
        try await journal.load().last?.kind
          == .pumpAmount(stopID: stop.id, amount: Edit.ml(70)))
      #expect(await store.undo())
      #expect(store.entries.map(\.value) == before.map(\.value))

      let again = try Edit.open(id, in: store)
      again.draft.amount.setText("80", locale: .current)
      // Written on the partner's phone before either change reached the other one.
      let theirs = Entry.pump(end: Self.date - 60, amount: nil, duration: 900)
      try await journal.append(
        CareEvent(
          kind: .correction(
            entryID: id, replacement: theirs, observed: try await journal.load().map(\.id))))
      await again.close()
      #expect(
        store.entries.map(\.value)
          == [.pump(end: Self.date - 60, amount: Edit.ml(80), duration: 900)])
    }
  }

  @Test func oldPoundsShowTheSameAfterUndo() async throws {
    let old = GrowthMeasurement(
      weight: Weight(value: 9.5, unit: .pounds), length: Length(value: 21.25, unit: .inches))
    let event = CareEvent(date: Self.date, kind: .growth(old))
    try await Edit.withStore([event]) { store, _, _ in
      let session = try Edit.open(event.id, in: store)
      session.draft.growth[.length] = GrowthField(.length, nil, hint: nil)
      await session.close()
      #expect(
        store.entries.map(\.value)
          == [.growth(date: Self.date, measurement: GrowthMeasurement(weight: old.weight))])
      #expect(await store.undo())
      guard case .growth(Self.date, let restored) = store.entries.first?.value else {
        Issue.record("No measurement")
        return
      }
      for units in [GrowthUnits.metric, .imperial] {
        let titles = [old, restored].map {
          TimelineEntry(id: event.id, value: .growth(date: Self.date, measurement: $0))
            .shownLogTitle(in: .milliliters, growthUnits: units)
        }
        #expect(titles[0] == titles[1])
      }
    }
  }

  @Test func undoStopsAfterThePartnersEdit() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Edit.withStore([event]) { store, journal, _ in
      let session = try Edit.open(event.id, in: store)
      session.draft.diaper = .mixed
      await session.close()
      let theirs = Entry.diaper(date: Self.date, kind: .dirty)
      try await journal.append(
        CareEvent(
          kind: .correction(
            entryID: event.id, replacement: theirs, observed: try await journal.load().map(\.id))))
      await store.refresh()
      #expect(await !store.undo())
      #expect(store.entries.map(\.value) == [theirs])
    }
  }
}
