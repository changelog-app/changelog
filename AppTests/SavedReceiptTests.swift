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
      (.pump(amount: amount, duration: nil), "Pump saved, 90 mL; Started \(shown)"),
      (.nursingSwitch(startID: UUID(), side: .right), "Switched to right; At \(shown)"),
      (
        .growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))),
        "Measurement saved; At \(shown)"
      ),
      (.note("Example note"), "Note saved; At \(shown)"),
    ]
    for (kind, text) in examples {
      let receipt = try #require(SavedReceipt(CareEvent(date: now, kind: kind), now: now))
      #expect("\(receipt.title); \(receipt.detail(entry: nil))" == text)
      #expect(receipt.announcement == "\(receipt.title).")
    }
  }

  @Test func aPumpSaysItsStartNotTheRingsTime() throws {
    let amount = Volume(value: 90, unit: .milliliters)
    let pump = CareEvent(date: now - 300, kind: .pump(amount: amount, duration: 600))
    let receipt = try #require(SavedReceipt(pump, radialMinutes: 5, now: now))
    #expect(receipt.detail(entry: nil) == "Started \(time(now - 900))")
    #expect(receipt.announcement == "Pump saved, 90 mL, started 15 minutes ago.")
  }

  @Test func laterChangesHaveNoReceipt() {
    let id = UUID()
    let amount = Volume(value: 90, unit: .milliliters)
    let kinds: [CareEvent.Kind] = [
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

  @Test(arguments: [
    CareEvent.Kind.note("Example note"),
    .growth(GrowthMeasurement(weight: Weight(value: 4, unit: .kilograms))),
  ])
  func undoRemovesAGrowthOrNoteEntry(_ kind: CareEvent.Kind) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    let kept = CareEvent(date: .now - 60, kind: kind)
    let taken = CareEvent(date: .now - 3600, kind: kind)
    try #require(await store.save(kept))
    try #require(await store.save(taken))
    let receipt = try #require(store.receipt)
    #expect(store.entry(for: receipt)?.id == taken.id)
    #expect(await store.undo(receipt))
    #expect(store.entries.map(\.id) == [kept.id])
  }

  /// The sides before the switch, the first one at the start.
  nonisolated static let sides: [[Side?]] = [
    [.left], [.both], [nil], [.left, .right], [.left, .right, .left, .right],
  ]

  @Test(arguments: sides, [5.0, 300])
  func undoOfASwitchBringsBackSideAndTimes(_ sides: [Side?], after gap: Double) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    let begin = Date.now - 3600
    let start = CareEvent(date: begin, kind: .nursingStart(side: sides[0]))
    try #require(await store.save(start))
    for (index, side) in sides.enumerated().dropFirst() {
      let side = try #require(side)
      try #require(
        await store.save(
          CareEvent(
            date: begin + Double(index) * 300, kind: .nursingSwitch(startID: start.id, side: side)))
      )
    }
    let before = store.entries
    let last = try #require(sides.last)
    let wrong: Side = last == .left ? .right : .left
    let date = begin + Double(sides.count - 1) * 300 + gap
    let stop = CareEvent(date: begin + 2400, kind: .nursingStop(startID: start.id))
    let untouched = Timeline(events: store.events + [stop]).entries.first
    try #require(
      await store.save(
        CareEvent(date: date, kind: .nursingSwitch(startID: start.id, side: wrong))))
    #expect(await store.undo(try #require(store.receipt)))
    #expect(store.entries == before)
    #expect(store.activeUndo == nil)
    let after = Timeline(events: store.events + [stop]).entries.first
    #expect(after?.value == untouched?.value)
    let stretches = (after?.nursingSplit?.stretches ?? [], untouched?.nursingSplit?.stretches ?? [])
    #expect(stretches.0.map(\.side) == stretches.1.map(\.side))
    // Core counts no side under 10 s: a switch that soon after another moves their border by that time.
    let moved = zip(stretches.0, stretches.1).map { abs($0.start.timeIntervalSince($1.start)) }
    #expect(moved.allSatisfy { $0 <= (gap < 10 ? gap : 0) })
  }

  @Test func aNewerChangeOfTheFeedEndsTheUndoOfASwitch() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = await store()
    let start = CareEvent(date: .now - 3600, kind: .nursingStart(side: .left))
    try #require(await store.save(start))
    let mine = CareEvent(date: .now - 1800, kind: .nursingSwitch(startID: start.id, side: .right))
    try #require(await store.save(mine))
    let receipt = try #require(store.receipt)
    #expect(store.canTakeBack(receipt))
    // The partner's phone writes to the same log.
    let partner = Journal(url: directory.appending(path: "events.jsonl"))
    try await partner.append(
      CareEvent(date: .now - 900, kind: .nursingSwitch(startID: start.id, side: .left)))
    await store.refresh()
    #expect(!store.canTakeBack(receipt))
    #expect(await !store.undo(receipt))
    #expect(store.summary?.openSide == .left)
  }
}
