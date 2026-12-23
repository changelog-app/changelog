import Foundation
import Testing

@testable import Core

@MainActor
struct FeedTimerActionTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var url: URL { directory.appending(path: "events.jsonl") }

  private func attributes(_ event: CareEvent) -> FeedTimerAttributes {
    let id = event.id.uuidString.lowercased()
    return FeedTimerAttributes(sessionID: id, byID: id)
  }

  @Test func timerArrivalObservationStopsAndRestartsAcrossBackground() throws {
    let arrivals = FeedTimerArrivals()
    arrivals.setForeground(true)
    let first = try #require(arrivals.observation)
    arrivals.setForeground(true)
    #expect(arrivals.observation == first)
    arrivals.setForeground(false)
    #expect(first.isCancelled)
    #expect(arrivals.observation == nil)
    arrivals.setForeground(true)
    defer { arrivals.setForeground(false) }
    let resumed = try #require(arrivals.observation)
    #expect(resumed != first)
    #expect(!resumed.isCancelled)
  }

  @Test func savedBannerDefersBackgroundSavesWithoutRestartingOnReactivation() {
    var banner = SavedBannerPresentation()
    #expect(banner.taskID(savedCount: 1, active: false) == nil)
    let first = banner.taskID(savedCount: 1, active: true)
    #expect(first != nil)
    banner.shownCount = first
    #expect(banner.taskID(savedCount: 1, active: false) == first)
    #expect(banner.taskID(savedCount: 1, active: true) == first)
    #expect(banner.taskID(savedCount: 2, active: false) == first)
    #expect(banner.taskID(savedCount: 2, active: true) != first)
  }

  @Test func coldStopTargetsOnlyTappedTimerAndPreservesReceipts() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: url)
    let pump = CareEvent(kind: .pumpStart)
    let feed = CareEvent(kind: .nursingStart(side: .both))
    try await journal.append(pump)
    try await journal.append(feed)
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let stop = await store.performTimerAction(
      .stop, attributes: attributes(pump), enabled: { true }, switched: {})
    #expect(stop == .saved)
    let receipt = try #require(store.confirmedPumpStop)
    #expect(receipt.kind == .pumpStop(startID: pump.id))
    #expect(store.pumpAmountTarget(for: pump.id) == receipt.id)
    #expect(store.summary?.openNursing?.id == feed.id)
    let repeated = await store.performTimerAction(
      .stop, attributes: attributes(pump), enabled: { true }, switched: {})
    #expect(repeated == .ignored)
    let end = await store.performTimerAction(
      .stop, attributes: attributes(feed), enabled: { true }, switched: {})
    #expect(end == .saved)
    let events = try await journal.load()
    let last = try #require(events.last)
    #expect(events.count == 4)
    #expect(last.kind == .nursingStop(startID: feed.id))
    #expect(store.banner == .saved(last))
    #expect(await store.save(.stopUndone(stopID: last.id)))
    #expect(store.summary?.openNursing?.id == feed.id)
  }

  @Test(arguments: [Side.left, .right, .both])
  func switchHoldsOnlyItsOwnButtonThroughConfirmation(side: Side) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: side))
    let journal = Journal(url: url)
    try await journal.append(feed)
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let timer = attributes(feed)
    func confirm() async {
      let repeated = await store.performTimerAction(
        .switchSide, attributes: timer, enabled: { true }, switched: {})
      #expect(repeated == .ignored)
      let stop = await store.performTimerAction(
        .stop, attributes: timer, enabled: { true }, switched: {})
      #expect(stop == .saved)
    }
    let result = await store.performTimerAction(
      .switchSide, attributes: timer, enabled: { true }, switched: confirm)
    #expect(result == .saved)
    let events = try await journal.load()
    #expect(
      events.map(\.kind) == [
        feed.kind, .nursingSwitch(startID: feed.id, side: side == .left ? .right : .left),
        .nursingStop(startID: feed.id),
      ])
  }

  @Test func practiceAndMissingSideOpenTodayWithoutWriting() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: nil))
    let journal = Journal(url: url)
    try await journal.append(feed)
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let practice = FeedTimerAttributes(sessionID: feed.id.uuidString, byID: UUID().uuidString)
    let stop = await store.performTimerAction(
      .stop, attributes: practice, enabled: { true }, switched: {})
    #expect(stop == .openToday)
    let missing = await store.performTimerAction(
      .switchSide, attributes: attributes(feed), enabled: { true }, switched: {})
    #expect(missing == .openToday)
    let disabled = await store.performTimerAction(
      .stop, attributes: attributes(feed), enabled: { false }, switched: {})
    #expect(disabled == .ignored)
    #expect(try await journal.load() == [feed])
  }

  @Test(arguments: [FeedTimerAction.stop, .switchSide])
  func failedReadBackRetriesOriginalEventOnly(action: FeedTimerAction) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: .left))
    try await Journal(url: url).append(feed)
    let journal = Journal(url: url) { _, _ in Data() }
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    var confirmations = 0
    let first = await store.performTimerAction(
      action, attributes: attributes(feed), enabled: { true }, switched: { confirmations += 1 })
    #expect(first == .ignored)
    #expect(confirmations == 0)
    let failed = try #require(store.failures.first)
    let retry = await store.performTimerAction(
      action, attributes: attributes(feed), enabled: { true }, switched: { confirmations += 1 })
    #expect(retry == .saved)
    #expect(confirmations == (action == .switchSide ? 1 : 0))
    #expect(store.banner == .saved(failed))
    #expect(try await journal.load() == [feed, failed])
  }

  @Test func unreadableColdJournalDoesNotConfirmOrWrite() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let journal = Journal(url: url)
    try await journal.append(feed)
    let unreadable = Data("invalid\n".utf8)
    try unreadable.write(to: url)
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let result = await store.performTimerAction(
      .switchSide, attributes: attributes(feed), enabled: { true },
      switched: { Issue.record("Unexpected confirmation") })
    #expect(result == .ignored)
    #expect(store.phase == .unavailable)
    #expect(try Data(contentsOf: url) == unreadable)
  }

  @Test func retryAfterReplacementLeavesNewSessionAlone() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let writer = Journal(url: url)
    try await writer.append(feed)
    let journal = Journal(url: url) { file, offset in
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      try handle.truncate(atOffset: offset)
      return Data()
    }
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let first = await store.performTimerAction(
      .switchSide, attributes: attributes(feed), enabled: { true }, switched: {})
    #expect(first == .ignored)
    try #require(store.failures.count == 1)
    let stop = CareEvent(kind: .nursingStop(startID: feed.id))
    let next = CareEvent(kind: .nursingStart(side: .right))
    try await writer.append(stop)
    try await writer.append(next)
    let retry = await store.performTimerAction(
      .switchSide, attributes: attributes(feed), enabled: { true }, switched: {})
    #expect(retry == .ignored)
    #expect(try await writer.load() == [feed, stop, next])
  }
}
