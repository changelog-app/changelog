import Foundation
import Testing

@testable import Core

@MainActor
struct FeedTimerSideTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  private func content(_ events: [CareEvent]) throws -> FeedTimerSystem.Content {
    let session = try #require(Timeline(events: events).openSessions.first)
    return try #require(FeedTimers.content(for: session))
  }

  @Test(arguments: [Side.left, .right, .both, nil])
  func nursingCarriesItsSide(side: Side?) throws {
    #expect(try content([CareEvent(kind: .nursingStart(side: side))]).state.side == side)
  }

  @Test func pumpingCarriesNoSideAndNoOtherField() throws {
    let state = try content([CareEvent(kind: .pumpStart)]).state
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
    #expect(Set(try #require(encoded as? [String: Any]).keys) == ["startedAtMs"])
  }

  @Test func contentFromAnOlderBuildHasNoSide() throws {
    let old = Data(#"{"startedAtMs":1234}"#.utf8)
    let state = try JSONDecoder().decode(FeedTimerAttributes.ContentState.self, from: old)
    #expect(state == .init(startedAtMs: 1_234, endedAtMs: nil))
  }

  @Test func onlyAConfirmedNursingTimerNamesItsSide() {
    let state = FeedTimerAttributes.ContentState(startedAtMs: 0, endedAtMs: nil, side: .right)
    let titles = [FeedTimerKind.nursing, .pumping, nil].map {
      FeedTimerFace(sessionID: "", kind: $0, state: state).title
    }
    #expect(titles == ["Nursing, right side", "Pumping", "Elapsed time"])
  }

  @Test func eachSideHasItsOwnGlyph() {
    let names = [Side.left, .right, .both, nil].map {
      let state = FeedTimerAttributes.ContentState(startedAtMs: 0, endedAtMs: nil, side: $0)
      return FeedTimerFace(sessionID: "", kind: .nursing, state: state).glyphName(.nursing)
    }
    #expect(names == ["glyph-nurse", "glyph-nurseR", "circle.fill", "circle"])
  }

  @Test func switchesInTheAppUpdateTheSameCardAndLeaveOnlyTheKindOnDisk() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let cards = TimerCards()
    let system = cards.system(in: directory)
    let feed = CareEvent(kind: .nursingStart(side: nil))
    var events = [feed]
    await FeedTimers.$system.withValue(system) {
      FeedTimers.reconcile(events, localStart: feed.id)
      await FeedTimers.drain()
      #expect(cards.sides == [nil])
      for side in [Side.left, .right] {
        events.append(CareEvent(kind: .nursingSwitch(startID: feed.id, side: side)))
        FeedTimers.reconcile(events)
        await FeedTimers.drain()
        #expect(cards.sides == [side])
      }
      FeedTimers.reconcile([feed])
      await FeedTimers.drain()
      #expect(cards.sides == [nil])
    }
    #expect(cards.requests == 1)
    let file = try #require(system.kindDirectory).appending(path: feed.id.uuidString.lowercased())
    #expect(try Data(contentsOf: file) == Data("nursing".utf8))
  }

  /// The card still holds the old side when the confirmation starts.
  @Test func confirmationShowsTheSavedSideTwice() async throws {
    try await confirm { cards, _, _ in
      #expect(cards.sides == [.right])
      #expect(cards.staleDates == [.distantPast])
    } after: { cards in
      #expect(cards.sides == [.right])
      #expect(cards.staleDates.allSatisfy { ($0 ?? .distantPast) > .now })
      #expect(cards.updates == 2)
    }
  }

  @Test func newerSwitchDuringTheConfirmationWins() async throws {
    try await confirm { cards, journal, feed in
      try await journal.append(CareEvent(kind: .nursingSwitch(startID: feed.id, side: .left)))
      FeedTimers.reconcile(try await journal.load())
      await FeedTimers.drain()
      #expect(cards.sides == [.left])
    } after: { cards in
      #expect(cards.sides == [.left])
      #expect(cards.updates == 2)
    }
  }

  /// Saved, but its card update is still on the way.
  @Test func confirmationNeverRestoresASideTheJournalReplaced() async throws {
    try await confirm { _, journal, feed in
      try await journal.append(CareEvent(kind: .nursingSwitch(startID: feed.id, side: .left)))
    } after: { cards in
      #expect(cards.updates == 1)
    }
  }

  @Test func stopDuringTheConfirmationWins() async throws {
    try await confirm { cards, journal, feed in
      try await journal.append(CareEvent(kind: .nursingStop(startID: feed.id)))
      FeedTimers.reconcile(try await journal.load())
      await FeedTimers.drain()
      #expect(cards.sessions.isEmpty)
    } after: { cards in
      #expect(cards.sessions.isEmpty)
      #expect(cards.updates == 1)
    }
  }

  private func confirm(
    during: (TimerCards, Journal, CareEvent) async throws -> Void, after: (TimerCards) -> Void
  ) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let cards = TimerCards()
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let feed = CareEvent(kind: .nursingStart(side: .left))
    try await journal.append(feed)
    try await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed], localStart: feed.id)
      await FeedTimers.drain()
      try await journal.append(CareEvent(kind: .nursingSwitch(startID: feed.id, side: .right)))
      var failure: (any Error)?
      await FeedTimers.confirmSwitch(feed.id, in: journal) {
        do { try await during(cards, journal, feed) } catch { failure = error }
      }
      if let failure { throw failure }
      after(cards)
    }
  }
}
