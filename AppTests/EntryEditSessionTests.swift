import Foundation
import Synchronization
import Testing

@testable import Core

/// An entry open in its drawer, from opening it to what the journal holds after it closed.
@MainActor
struct EntryEditSessionTests {
  nonisolated static let date = Date(timeIntervalSince1970: 1_767_700_800)

  nonisolated static func ml(_ value: Double) -> Volume { Volume(value: value, unit: .milliliters) }

  /// One entry of every kind, each with seconds the drawer doesn't show.
  nonisolated static let kinds: [CareEvent.Kind] = [
    .bottle(amount: ml(90), milk: .formula), .diaper(.wet), .pump(amount: ml(80), duration: 754),
    .pump(amount: nil, duration: nil), .note("Slept well"),
    .growth(GrowthMeasurement(weight: Weight(value: 4200, unit: .grams))),
  ]

  static func withStore(
    _ events: [CareEvent], clock: QuickLogUndoTests.ManualClock = .init(),
    _ test: @MainActor (QuickLogStore, Journal, URL) async throws -> Void
  ) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      for event in events { try await env.journal.appendUnchecked(event) }
      let store = QuickLogStore(
        source: .local(env.journal), widgetPublisher: .discarding, undoClock: clock.clock())
      await store.refresh()
      try await test(store, env.journal, url)
    }
  }

  static func open(_ id: UUID, in store: QuickLogStore) throws -> EntryEditSession {
    let entry = try #require(store.entries.first { $0.id == id })
    return EntryEditSession(store: store, entry: entry, growthUnits: .metric)
  }

  static func change(_ draft: inout EntryDraft) {
    switch draft.kind {
    case .bottle: draft.milk = .breastMilk
    case .diaper: draft.diaper = .mixed
    case .nursing: draft.date -= 60
    case .pump: draft.minutes = 20
    case .growth: draft.date -= 86400
    case .note: draft.note += " after lunch"
    }
  }

  @Test func howeverTheDrawerClosesItWritesOnce() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Self.withStore([event]) { store, journal, _ in
      let session = try Self.open(event.id, in: store)
      session.draft.diaper = .mixed
      var host = EntryEditHost()
      host.shows(session)
      host.shows(nil)
      #expect(try await journal.load().count == 1)
      // Done and a swipe both end here. Another drawer in its place counts as closed as well.
      host.dismissed(showing: nil)
      host.dismissed(showing: nil)
      host.shows(try Self.open(event.id, in: store))
      await session.close()
      while store.savedCount == 0 { await Task.yield() }
      await session.delete()
      #expect(try await journal.load().count == 2)
      #expect(store.entries.map(\.value) == [.diaper(date: Self.date, kind: .mixed)])
    }
  }

  @Test func anotherEntryInItsPlaceSavesTheFirst() async throws {
    let events = [Self.date, Self.date - 60].map { CareEvent(date: $0, kind: .diaper(.wet)) }
    try await Self.withStore(events) { store, _, _ in
      let (first, second) = (
        try Self.open(events[0].id, in: store), try Self.open(events[1].id, in: store)
      )
      first.draft.diaper = .mixed
      var host = EntryEditHost()
      host.shows(first)
      host.shows(second)
      host.dismissed(showing: second)
      while store.savedCount == 0 { await Task.yield() }
      #expect(store.entries.first?.value == .diaper(date: Self.date, kind: .mixed))
      second.draft.diaper = .dirty
      host.dismissed(showing: nil)
      while store.savedCount == 1 { await Task.yield() }
      #expect(store.entries.last?.value == .diaper(date: Self.date - 60, kind: .dirty))
    }
  }

  @Test(arguments: kinds)
  func unchangedWritesNothing(_ kind: CareEvent.Kind) async throws {
    let event = CareEvent(date: Self.date + 0.25, kind: kind)
    try await Self.withStore([event]) { store, _, url in
      let bytes = try Data(contentsOf: url)
      let session = try Self.open(event.id, in: store)
      session.draft.amount.switchUnit(to: .fluidOunces)
      session.draft.growth.switchUnits(to: .imperial)
      session.draft.minutes = session.draft.minutes.map { $0 + 1 }
      session.draft.minutes = session.draft.minutes.map { $0 - 1 }
      #expect(session.issue == nil)
      await session.close()
      #expect(try Data(contentsOf: url) == bytes)
      #expect(store.banner == nil)
      #expect(store.activeUndo == nil)
    }
  }

  struct Wrong: CustomTestStringConvertible {
    let testDescription: String
    var kind = CareEvent.Kind.diaper(.wet)
    let place: EntryDraft.Place
    let reason: String
    let change: @Sendable (inout EntryDraft) -> Void
  }

  nonisolated static let wrong = [
    Wrong(
      testDescription: "future", place: .time, reason: "Choose a time that isn't in the future."
    ) { $0.date = .now + 3600 },
    Wrong(
      testDescription: "zero", kind: .bottle(amount: ml(90)), place: .amount,
      reason: "Enter an amount greater than zero, or leave it blank."
    ) { $0.amount.setText("0", locale: .current) },
    Wrong(
      testDescription: "too large", kind: .pump(amount: ml(90), duration: nil), place: .amount,
      reason: "Enter up to 500 mL, or leave it blank."
    ) { $0.amount.setText("900", locale: .current) },
    Wrong(
      testDescription: "empty note", kind: .note("Slept well"), place: .note,
      reason: "Write a note."
    ) { $0.note = " \n" },
    Wrong(
      testDescription: "long note", kind: .note("Slept well"), place: .note,
      reason: "Keep your note to 500 characters."
    ) { $0.note = String(repeating: "a", count: 501) },
    Wrong(
      testDescription: "no measurement", kind: kinds[5], place: .growth,
      reason: "Enter at least one measurement."
    ) { $0.growth = GrowthDraft() },
  ]

  @Test(arguments: wrong)
  func aWrongValueIsNeverSaved(_ wrong: Wrong) async throws {
    let event = CareEvent(date: Self.date, kind: wrong.kind)
    try await Self.withStore([event]) { store, _, url in
      let bytes = try Data(contentsOf: url)
      let session = try Self.open(event.id, in: store)
      wrong.change(&session.draft)
      #expect(session.issue == .init(place: wrong.place, reason: wrong.reason))
      await session.close()
      #expect(try Data(contentsOf: url) == bytes)
      #expect(store.banner == .rejected(wrong.reason))
      #expect(store.entries.map(\.value) == [session.draft.original.value])
      #expect(store.activeUndo == nil)
    }
  }

  enum WrongFeed: CaseIterable { case endBeforeStart, futureEnd, startInOther, endInOther, running }

  @Test(arguments: WrongFeed.allCases)
  func aWrongFeedSaysWhereToCorrectIt(_ wrong: WrongFeed) async throws {
    func feed(_ start: TimeInterval, minutes: Double?) -> [CareEvent] {
      let started = CareEvent(date: Self.date + start, kind: .nursingStart(side: .left))
      let stopped = minutes.map {
        CareEvent(date: started.date + $0 * 60, kind: .nursingStop(startID: started.id))
      }
      return [started, stopped].compactMap { $0 }
    }
    let edited = feed(0, minutes: 10)
    let others =
      feed(-3600, minutes: 10) + feed(3600, minutes: wrong == .running ? nil : 10)
    try await Self.withStore(edited + others) { store, _, url in
      let bytes = try Data(contentsOf: url)
      let session = try Self.open(edited[0].id, in: store)
      let place: EntryDraft.Place
      switch wrong {
      case .endBeforeStart: (session.draft.end, place) = (Self.date - 60, .end)
      case .futureEnd: (session.draft.end, place) = (.now + 3600, .end)
      case .startInOther: (session.draft.date, place) = (Self.date - 3300, .start)
      case .endInOther: (session.draft.end, place) = (Self.date + 3700, .end)
      case .running:
        session.draft.setRunning(true, now: .now)
        place = .running
      }
      let issue = try #require(session.issue)
      #expect(issue.place == place)
      await session.close()
      #expect(store.banner == .rejected(issue.reason))
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test(arguments: [true, false])
  func deleteDropsTheDraftAndOffersUndo(running: Bool) async throws {
    let start = CareEvent(date: Self.date, kind: .nursingStart(side: .left))
    let stop = CareEvent(date: Self.date + 600, kind: .nursingStop(startID: start.id))
    try await Self.withStore(running ? [start] : [start, stop]) { store, journal, _ in
      let before = store.entries
      let session = try Self.open(start.id, in: store)
      session.draft.tapSide(.right)
      await session.delete()
      await session.close()
      #expect(store.entries.isEmpty)
      #expect(try await journal.load().count == (running ? 2 : 3))
      #expect(await store.undo())
      #expect(store.entries == before)
    }
  }
}

/// What gets in the way of saving.
extension EntryEditSessionTests {
  enum Meanwhile: CaseIterable { case changed, deleted }

  @Test(arguments: Meanwhile.allCases, [true, false])
  func theOtherPhoneIsNeverOverwritten(_ meanwhile: Meanwhile, known: Bool) async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Self.withStore([event]) { store, journal, _ in
      let session = try Self.open(event.id, in: store)
      session.draft.diaper = .mixed
      let theirs: Entry? = meanwhile == .changed ? .diaper(date: Self.date, kind: .dirty) : nil
      try await journal.append(
        CareEvent(
          kind: .correction(entryID: event.id, replacement: theirs, observed: [event.id])))
      if known { await store.refresh() }
      await session.close()
      #expect(try await journal.load().count == 2)
      #expect(store.entries.map(\.value) == [theirs].compactMap { $0 })
      guard case .rejected(let reason) = store.banner else {
        Issue.record("No message")
        return
      }
      #expect(reason.hasPrefix("This entry changed."))
    }
  }

  @Test(arguments: [true, false])
  func aBusyStoreGetsTheChangeAfterwards(erased: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { _, url in
      let (started, signal) = AsyncStream<Void>.makeStream()
      let release = DispatchSemaphore(value: 0)
      let pauses = Mutex(false)
      let journal = Journal(url: url) { url, offset in
        if pauses.withLock({ $0 }) {
          signal.yield()
          _ = release.wait(timeout: .now() + 5)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        return try file.readToEnd() ?? Data()
      }
      let event = CareEvent(date: Self.date, kind: .diaper(.wet))
      try await journal.append(event)
      let store = QuickLogStore(journal: journal, publisher: .discarding)
      await store.refresh()
      let session = try Self.open(event.id, in: store)
      session.draft.diaper = .mixed
      pauses.withLock { $0 = true }
      let other = Task { await store.save(.diaper(.dirty)) }
      for await _ in started { break }
      #expect(store.phase == .working)
      let closing = Task { await session.close() }
      await Task.yield()
      pauses.withLock { $0 = false }
      if erased { store.resetAfterErase() }
      release.signal()
      _ = await other.value
      await closing.value
      #expect(try await journal.load().count == (erased ? 2 : 3))
    }
  }

  @Test(arguments: [true, false])
  func anUnreadableJournalKeepsTheChangeForRetry(deletes: Bool) async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Self.withStore([event]) { store, _, url in
      let session = try Self.open(event.id, in: store)
      let bytes = try Data(contentsOf: url)
      session.draft.diaper = .mixed
      try Data("invalid\n".utf8).write(to: url)
      await store.refresh()
      #expect(store.phase == .unavailable)
      if deletes { await session.delete() } else { await session.close() }
      let failure = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()
      #expect(await store.retry(failure.id))
      let expected: [Entry] = deletes ? [] : [.diaper(date: Self.date, kind: .mixed)]
      #expect(store.entries.map(\.value) == expected)
      #expect(await store.undo())
      #expect(store.entries.map(\.value) == [session.draft.original.value])
    }
  }

  @Test func aFailedWriteOffersUndoAfterRetry() async throws {
    let event = CareEvent(date: Self.date, kind: .diaper(.wet))
    try await Self.withStore([event]) { store, _, url in
      let session = try Self.open(event.id, in: store)
      session.draft.diaper = .mixed
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      await session.close()
      let failure = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()
      #expect(await store.retry(failure.id))
      #expect(await store.undo())
      #expect(store.entries.map(\.value) == [session.draft.original.value])
    }
  }

  @Test func anUnaddedNoteStaysUntilItIsAddedOrErased() async throws {
    try await Self.withStore([]) { store, _, _ in
      let note = NoteDraft()
      note.forget(unless: store.eraseGeneration)
      note.text = " "
      #expect(await !note.add(to: store, at: Self.date))
      note.text = "Slept well"
      note.forget(unless: store.eraseGeneration)
      #expect(note.text == "Slept well")
      #expect(await note.add(to: store, at: Self.date))
      #expect(note.text.isEmpty)
      #expect(store.entries.map(\.value) == [.note(date: Self.date, text: "Slept well")])
      note.text = "Woke up"
      store.resetAfterErase()
      note.forget(unless: store.eraseGeneration)
      #expect(note.text.isEmpty)
    }
  }
}
