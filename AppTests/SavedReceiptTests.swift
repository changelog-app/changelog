import Foundation
import Testing

@testable import Core

@MainActor
struct SavedReceiptTests {
  private let now = Date(timeIntervalSinceReferenceDate: 120_000)
  private let directory = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString)

  private func store(
    unconfirmed: Bool = false, clock: @escaping () -> Date = { .now }
  ) async -> QuickLogStore {
    let url = directory.appending(path: "events.jsonl")
    let journal = unconfirmed ? Journal(url: url) { _, _ in Data() } : Journal(url: url)
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .discarding, clock: clock)
    await store.refresh()
    return store
  }

  private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

  @Test func everyLoggedKindKeepsTheRingsWords() throws {
    let amount = Volume(value: 90, unit: .milliliters)
    let shown = time(now)
    let examples: [(CareEvent.Kind, String)] = [
      (.bottle(amount: amount, milk: .formula), "Bottle saved, formula; 90 mL at \(shown)"),
      (.bottle(amount: nil), "Bottle saved; At \(shown)"),
      (.diaper(.preselected), "Mixed diaper saved; At \(shown)"),
      (.nursingStart(side: .left), "Feed started; Left side, at \(shown)"),
      (.nursingStart(side: .both), "Feed started; Both sides, at \(shown)"),
      (.nursingStart(side: nil), "Feed started; At \(shown)"),
      (.nursingStop(startID: UUID()), "Feed saved; Ended \(shown)"),
      (.pump(amount: amount, duration: nil), "Pump saved, 90 mL; Ended \(shown)"),
    ]
    for (kind, text) in examples {
      let receipt = try #require(SavedReceipt(CareEvent(date: now, kind: kind), now: now))
      #expect("\(receipt.title); \(receipt.detail(entry: nil))" == text)
      #expect(receipt.announcement == "\(receipt.title).")
    }
  }

  @Test func laterChangesHaveNoReceipt() {
    let id = UUID()
    let amount = Volume(value: 90, unit: .milliliters)
    let kinds: [CareEvent.Kind] = [
      .nursingSwitch(startID: id, side: .right), .note("Example note"),
      .growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))),
      .pumpAmount(stopID: id, amount: amount), .stopUndone(stopID: id),
      .correction(entryID: id, replacement: nil),
    ]
    #expect(kinds.allSatisfy { SavedReceipt(CareEvent(date: now, kind: $0), now: now) == nil })
  }

  @Test func ageStaysAsItWasWhenTheSaveConfirmed() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    var clock = Date.now
    let store = await store { clock }
    let diaper = CareEvent(date: clock - 15 * 60, kind: .diaper(.wet))
    try #require(await store.save(diaper))
    clock += 5 * 60
    let receipt = try #require(store.receipt)
    #expect(receipt.detail(entry: nil) == "At \(time(diaper.date)), 15min ago")
    #expect(receipt.announcement == "Wet diaper saved, 15 minutes ago.")
    store.dismissSaved(diaper.id)
    #expect(store.receipt == nil)
  }

  @Test func undoAndEditReachTheDiaperJustLogged() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    // The one logged last is not the newest on the Timeline.
    let newer = CareEvent(date: .now - 60, kind: .diaper(.wet))
    let older = CareEvent(date: .now - 3600, kind: .diaper(.wet))
    try #require(await store.save(newer))
    try #require(await store.save(older))
    let receipt = try #require(store.receipt)
    #expect(store.entry(for: receipt)?.id == older.id)
    #expect(await store.undo(receipt))
    #expect(store.entries.map(\.id) == [newer.id])
    #expect(store.receipt == nil)
  }

  @Test func undoResumesAStoppedFeed() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    let start = CareEvent(date: .now - 600, kind: .nursingStart(side: .left))
    try #require(await store.save(start))
    #expect(store.receipt?.title == "Feed started")
    try #require(await store.save(.nursingStop(startID: start.id)))
    let receipt = try #require(store.receipt)
    let entry = try #require(store.entry(for: receipt))
    #expect(entry.id == start.id)
    #expect(receipt.detail(entry: entry) == "Ended \(time(receipt.event.date)), 10min")
    #expect(await store.undo(receipt))
    #expect(store.summary?.openNursing?.id == start.id)
  }

  @Test func pastFeedShowsItsEndAndIsUndoneWhole() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    let end = Date.now - 15 * 60
    try #require(await store.savePastFeed(side: .left, duration: 600, endingAt: end))
    let receipt = try #require(store.receipt)
    #expect(receipt.title == "Feed saved")
    let entry = try #require(store.entry(for: receipt))
    #expect(receipt.detail(entry: entry) == "Ended \(time(end)), 10min")
    #expect(receipt.announcement == "Feed saved, 15 minutes ago.")
    #expect(await store.undo(receipt))
    #expect(store.entries.isEmpty)
    #expect(store.summary?.openNursing == nil)
  }

  @Test func retriedEntryCanStillBeUndone() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store(unconfirmed: true)
    #expect(await !store.save(.diaper(.dirty)))
    #expect(store.receipt == nil)
    let failed = try #require(store.failures.first)
    #expect(await store.retry(failed.id))
    let receipt = try #require(store.receipt)
    #expect(receipt.event.id == failed.id)
    // This journal never confirms at first, so the removal needs its own Retry.
    #expect(await !store.undo(receipt))
    let removal = try #require(store.failures.first)
    #expect(await store.retry(removal.id))
    #expect(store.entries.isEmpty)
    #expect(store.receipt == nil)
  }
}
