import Foundation
import Testing

@testable import Core

@MainActor
struct TimelineRemovalTests {
  private static let end = Date(timeIntervalSince1970: 1_767_268_800)

  /// One of each finished kind; the nursing has time on both sides.
  private static func finished() -> [CareEvent] {
    let nursing = CareEvent(date: end - 5000, kind: .nursingStart(side: .left))
    let weight = Weight(value: 4.2, unit: .kilograms)
    return [
      nursing,
      CareEvent(date: end - 4400, kind: .nursingSwitch(startID: nursing.id, side: .right)),
      CareEvent(date: end - 3800, kind: .nursingStop(startID: nursing.id)),
      CareEvent(
        date: end - 3000,
        kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .breastMilk)),
      CareEvent(date: end - 2500, kind: .diaper(.mixed)),
      CareEvent(
        date: end - 2000,
        kind: .pump(amount: Volume(value: 90, unit: .milliliters), duration: 900)),
      CareEvent(date: end - 1500, kind: .growth(GrowthMeasurement(weight: weight))),
      CareEvent(date: end - 1000, kind: .note("Nap")),
    ]
  }

  @Test func onlyFinishedEntriesOfAReadyJournalCanBeDeleted() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let finished = Self.finished()
      // Two phones can each start a feed: the older one is still open, but not `openNursing`.
      let older = CareEvent(date: Self.end - 600, kind: .nursingStart(side: .left))
      let newer = CareEvent(date: Self.end - 300, kind: .nursingStart(side: .right))
      let pump = CareEvent(date: Self.end - 200, kind: .pumpStart)
      for event in finished + [older, pump] { try await env.journal.append(event) }
      let partner = url.deletingLastPathComponent().appending(path: "partner.jsonl")
      try await Journal(url: partner).append(newer)
      try (Data(contentsOf: url) + Data(contentsOf: partner)).write(to: url)
      let store = QuickLogStore(source: .local(env.journal), widgetPublisher: .discarding)
      let entry = finished[3].id
      #expect(!store.canDeleteFromTimeline(entry))
      await store.refresh()
      #expect(store.summary?.openNursing?.id == newer.id)
      let deletable = store.entries.map(\.id).filter(store.canDeleteFromTimeline)
      #expect(Set(deletable) == Set([0, 3, 4, 5, 6, 7].map { finished[$0].id }))
      #expect(store.entries.count == deletable.count + 3)

      try Data("invalid\n".utf8).write(to: url)
      await store.refresh()
      #expect(!store.canDeleteFromTimeline(entry))
    }
  }

  @Test func focusGoesToNextThenPreviousThenUndo() {
    let rows = [UUID(), UUID(), UUID()]
    #expect(RemovalFocus.after(removing: rows[0], from: rows) == .entry(rows[1]))
    #expect(RemovalFocus.after(removing: rows[2], from: rows) == .entry(rows[1]))
    #expect(RemovalFocus.after(removing: rows[0], from: [rows[0]]) == .undo)
  }

  @Test func undoRestoresEveryKindExactlyOnBothPhones() async throws {
    try await CareShortcutsTests.withEnvironment { _, url in
      let directory = url.deletingLastPathComponent()
      let hub = InMemorySyncHub()
      let store = QuickLogStore(
        source: .practice(
          try SyncSession.practice(
            directory: directory.appending(path: "a"),
            transport: hub.endpoint(phone: SyncSession.youID))),
        widgetPublisher: .discarding)
      let partner = QuickLogStore(
        session: try SyncSession.practice(
          directory: directory.appending(path: "b"),
          transport: hub.endpoint(phone: SyncSession.partnerID),
          caregiverID: SyncSession.partnerID))
      await store.refresh()
      await partner.refresh()
      for event in Self.finished() { try #require(await store.save(event)) }
      @MainActor func sync() async {
        await store.syncTask?.value
        await partner.retrySync()
      }
      @MainActor func totals(_ store: QuickLogStore) -> [String] {
        TimelineDays.group(store.entries, now: Self.end, calendar: .current)
          .map { $0.summary(runningIDs: []) }
      }
      await sync()
      let entries = store.entries
      let summary = store.summary
      let days = totals(store)
      #expect(entries.contains { $0.nursingSplit != nil })
      #expect(partner.entries == entries)

      for entry in entries {
        #expect(await store.correct(entry.id, replacement: nil, expecting: entry.value))
        await sync()
        #expect(store.entries == entries.filter { $0.id != entry.id })
        #expect(partner.entries == store.entries)
        switch entry.value {
        case .growth, .note: #expect(totals(store) == days)
        default: #expect(totals(store) != days)
        }
        #expect(await store.undo())
        await sync()
        #expect(store.entries == entries && store.summary == summary && totals(store) == days)
        #expect(partner.entries == entries)
      }
    }
  }

  @Test func changedEntryStaysAndIsNotRemoved() async throws {
    try await CareShortcutsTests.withEnvironment { env, _ in
      let store = QuickLogStore(source: .local(env.journal), widgetPublisher: .discarding)
      await store.refresh()
      try #require(await store.save(.diaper(.wet)))
      let shown = try #require(store.entries.first)
      let edited = Entry.diaper(date: shown.value.date, kind: .dirty)
      try await env.journal.append(
        CareEvent(
          kind: .correction(entryID: shown.id, replacement: edited, observed: [shown.id])))
      #expect(await !store.correct(shown.id, replacement: nil, expecting: shown.value))
      #expect(store.entries.map(\.value) == [edited])
      #expect(store.undoEntry == nil)
      guard case .rejected = store.banner else {
        Issue.record("No rejection shown")
        return
      }
    }
  }

  @Test func discardingAFailedRemovalKeepsTheEntry() async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let store = QuickLogStore(source: .local(env.journal), widgetPublisher: .discarding)
      await store.refresh()
      try #require(await store.save(.diaper(.wet)))
      let entry = try #require(store.entries.first)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      #expect(await !store.correct(entry.id, replacement: nil, expecting: entry.value))
      let failure = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()
      #expect(store.entries == [entry])
      await store.discard(failure.id)
      #expect(store.failures.isEmpty && store.entries == [entry] && store.undoEntry == nil)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }
}
