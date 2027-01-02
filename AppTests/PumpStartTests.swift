import Foundation
import Testing

@testable import Core

/// People enter and see when a pump started. Its end and length are stored.
@MainActor
struct PumpStartTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private var now: Date { Self.now }
  private let future =
    "A pump can't end in the future. Start earlier or shorten the duration."

  private static func pump(ended minutes: Int, length: Int?) -> CareEvent {
    CareEvent(
      date: now - Double(minutes * 60),
      kind: .pump(amount: nil, duration: length.map { Double($0 * 60) }))
  }

  private func withDraft(
    _ events: [CareEvent] = [], _ test: (LogDrawerDraft, QuickLogStore) async throws -> Void
  ) async throws {
    try await EntryEditSessionTests.withStore(events) { store, _, _ in
      let draft = LogDrawerDraft(.pump, in: store)
      draft.fill(from: store, unit: .milliliters)
      try await test(draft, store)
    }
  }

  /// Minutes before `now`.
  private func start(_ draft: LogDrawerDraft, at now: Date = now) -> Double {
    now.timeIntervalSince(draft.start.date(at: now)) / 60
  }

  private func overlap(startedMinutesAgo minutes: Int) -> String {
    let clock = (now - Double(minutes * 60)).formatted(date: .omitted, time: .shortened)
    return "Overlaps the pump that started \(clock)."
  }

  @Test(arguments: [(nil, 15.0), (25, 25.0)] as [(Int?, Double)])
  func opensWithoutALengthAndCountsBackByTheLastOne(known: Int?, back: Double) async throws {
    let events = known.map {
      [Self.pump(ended: 600, length: $0), Self.pump(ended: 300, length: nil)]
    }
    try await withDraft(events ?? []) { draft, _ in
      #expect(draft.minutes == nil)
      #expect(start(draft) == back)
      let event = draft.pump(startingAt: draft.start.date(at: now))
      #expect(event.date == now - back * 60)
      #expect(event.kind == .pump(amount: nil, duration: nil))
    }
  }

  @Test func anUntouchedStartMovesWithTheLength() async throws {
    try await withDraft([Self.pump(ended: 600, length: 25)]) { draft, _ in
      // Log is tapped minutes after the drawer opened: the pump ends then.
      let log = now + 240
      for minutes in [10, 11, 40] {
        draft.minutes = minutes
        #expect(start(draft, at: log) == Double(minutes))
        let event = draft.pump(startingAt: draft.start.date(at: log))
        #expect(event.date == log)
        #expect(event.kind == .pump(amount: nil, duration: Double(minutes * 60)))
      }
      draft.minutes = nil
      #expect(start(draft, at: log) == 25)
    }
  }

  /// Entries keep milliseconds. Rounded up, a pump that ends now would end after now.
  @Test func aPumpThatEndsNowFitsAtAnyFractionOfASecond() async throws {
    try await withDraft { draft, store in
      for minutes in [nil, 10] {
        draft.minutes = minutes
        for now in [now + 0.0004, now + 0.0006] {
          #expect(draft.pumpIssue(draft.start.date(at: now), now, in: store) == nil)
        }
      }
    }
  }

  @Test func aStartSetByHandStays() async throws {
    try await withDraft { draft, store in
      let chosen = LogTimeSelection.clock(now - 3600)
      draft.start = chosen
      for minutes in [30, 60, nil] {
        draft.minutes = minutes
        #expect(draft.start == chosen)
        #expect(
          draft.pump(startingAt: now - 3600).date == now - 3600 + Double((minutes ?? 0) * 60))
        #expect(draft.pumpIssue(now - 3600, now, in: store) == nil)
      }
      draft.minutes = 61
      #expect(draft.pumpIssue(now - 3600, now, in: store) == future)
    }
  }

  @Test func aCountedBackStartInsideAnotherPumpCanBeLeft() async throws {
    // From 25 to 5 minutes ago. The new drawer opens 20 minutes ago.
    try await withDraft([Self.pump(ended: 5, length: 20)]) { draft, store in
      #expect(start(draft) == 20)
      let shown = draft.start.date(at: now)
      #expect(draft.pumpIssue(shown, now, in: store) == overlap(startedMinutesAgo: 25))

      let picked = draft.start.choosingClockTime(now - 3600, at: now) {
        draft.pumpIssue($0, now, $1, in: store)
      }
      #expect(picked.selection == .clock(now - 3600))
      #expect(picked.limit == nil)

      draft.minutes = 5
      #expect(draft.pumpIssue(draft.start.date(at: now), now, in: store) == nil)
    }
  }

  @Test func anEarlierStepNeverJumpsOverAPump() async throws {
    // From 32 to 31 minutes ago, shorter than a step.
    try await withDraft([Self.pump(ended: 31, length: 1)]) { draft, store in
      draft.minutes = 10
      let shown = now - 30 * 60
      let step = now - 42 * 60
      #expect(draft.pumpIssue(shown, now, in: store) == nil)
      #expect(draft.pumpIssue(step, now, in: store) == nil)
      #expect(draft.pumpIssue(step, now, shown, in: store) == overlap(startedMinutesAgo: 32))
    }
  }

  @Test func theStoredPumpReadsBackWithItsStart() async throws {
    let now = Date.now
    try await EntryEditSessionTests.withStore([]) { store, journal, _ in
      let draft = LogDrawerDraft(.pump, in: store)
      draft.fill(from: store, unit: .milliliters)
      draft.minutes = 20
      let event = draft.pump(startingAt: draft.start.date(at: now))
      try #require(await store.save(event))
      let stored = try #require(try await journal.load().first)
      #expect(stored.kind == .pump(amount: nil, duration: 1200))
      #expect(abs(stored.date.timeIntervalSince(now)) < 0.01)
      let shown = try #require(store.entries.first?.value.date)
      #expect(abs(shown.timeIntervalSince(now - 1200)) < 0.01)
      #expect(LogDrawerDraft(.pump, in: store).minutes == nil)
    }
  }

  @Test func anEditCannotEndAPumpInTheFuture() async throws {
    let event = CareEvent(date: .now - 300, kind: .pump(amount: nil, duration: 600))
    try await EntryEditSessionTests.withStore([event]) { store, _, _ in
      var draft = EntryDraft(try #require(store.entries.first))
      draft.minutes = 15
      #expect(store.issue(in: draft) == nil)
      draft.minutes = 16
      #expect(store.issue(in: draft) == .init(place: .time, reason: future))
      await store.save(draft, addingAmountTo: nil)
      #expect(store.entries.first?.value == draft.original.value)
    }
  }
}
