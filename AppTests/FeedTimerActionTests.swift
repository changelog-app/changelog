import Foundation
import Synchronization
import Testing

@testable import Core

private final class TimerCards: Sendable {
  private struct State {
    var cards: [String: (FeedTimerAttributes, FeedTimerSystem.Content)] = [:]
    var requests = 0
    var authorizationChecks = 0
    var enabled = true
    var authorized = true
  }

  private let state = Mutex(State())
  var sessions: Set<UUID> {
    state.withLock { Set($0.cards.keys.compactMap(UUID.init(uuidString:))) }
  }
  var requests: Int { state.withLock { $0.requests } }
  var authorizationChecks: Int { state.withLock { $0.authorizationChecks } }

  func setEnabled(_ enabled: Bool) { state.withLock { $0.enabled = enabled } }
  func setAuthorized(_ authorized: Bool) { state.withLock { $0.authorized = authorized } }

  func system(in directory: URL, eraseBlocked: Bool? = nil) -> FeedTimerSystem {
    FeedTimerSystem(
      visibility: TimerVisibilityFile(journal: directory),
      kindDirectoryOverride: directory.appending(path: "TimerKinds"),
      enabled: { self.state.withLock { $0.enabled } },
      authorized: {
        self.state.withLock {
          $0.authorizationChecks += 1
          return $0.authorized
        }
      },
      eraseBlocked: { eraseBlocked ?? PhoneErase.blocked },
      active: {
        let cards = self.state.withLock { $0.cards }
        return cards.map { id, card in
          FeedTimerSystem.Card(
            id: id, attributes: card.0, content: card.1,
            dismiss: { self.state.withLock { $0.cards[id] = nil } },
            update: { content in self.state.withLock { $0.cards[id]?.1 = content } })
        }
      },
      request: { attributes, content in
        self.state.withLock {
          $0.requests += 1
          $0.cards[attributes.sessionID] = (attributes, content)
        }
        return attributes.sessionID
      })
  }
}

@MainActor
struct FeedTimerActionTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var url: URL { directory.appending(path: "events.jsonl") }

  private func attributes(_ event: CareEvent) -> FeedTimerAttributes {
    let id = event.id.uuidString.lowercased()
    return FeedTimerAttributes(sessionID: id, byID: id)
  }

  @Test func offDismissesBothCardsAndBlocksNewStartsUntilReenabled() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cards = TimerCards()
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let pump = CareEvent(kind: .pumpStart)
    await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, pump])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id, pump.id])
      cards.setEnabled(false)
      FeedTimers.preferenceChanged(enabled: false, events: [feed, pump])
      await FeedTimers.drain()
      #expect(cards.sessions.isEmpty)

      let next = CareEvent(kind: .pumpStart)
      let events = [feed, pump, CareEvent(kind: .pumpStop(startID: pump.id)), next]
      FeedTimers.reconcile(events, localStart: next.id)
      await FeedTimers.drain()
      #expect(cards.authorizationChecks == 1)
      #expect(cards.requests == 2)
      #expect(cards.sessions.isEmpty)

      cards.setEnabled(true)
      FeedTimers.preferenceChanged(enabled: true, events: events)
      FeedTimers.reconcile(events)
      await FeedTimers.drain()
      #expect(cards.sessions.isEmpty)
      let fresh = CareEvent(kind: .nursingStart(side: .right))
      FeedTimers.reconcile(events + [CareEvent(kind: .nursingStop(startID: feed.id)), fresh])
      await FeedTimers.drain()
      #expect(cards.sessions == [fresh.id])
    }
  }

  @Test func systemDenialPreventsRequestsWithoutOptingOut() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let cards = TimerCards()
    let feed = CareEvent(kind: .nursingStart(side: .left))
    cards.setAuthorized(false)
    await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed], localStart: feed.id)
      await FeedTimers.drain()
      #expect(cards.authorizationChecks == 1)
      #expect(cards.requests == 0)
      cards.setAuthorized(true)
      FeedTimers.reconcile([feed])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id])
    }
  }

  @Test(arguments: [true, false])
  func stopWithPublishingPausedCleansUpOnlyDuringErase(blocked: Bool) async throws {
    try await CareShortcutsTests.withEnvironment(publisher: .disabled) { env, url in
      let cards = TimerCards()
      let directory = url.deletingLastPathComponent()
      let feed = CareEvent(kind: .nursingStart(side: .left))
      let pump = CareEvent(kind: .pumpStart)
      try await env.journal.append(feed)
      try await env.journal.append(pump)
      let store = QuickLogStore(journal: env.journal, publisher: .disabled)
      await FeedTimers.$system.withValue(cards.system(in: directory, eraseBlocked: false)) {
        FeedTimers.reconcile([feed, pump])
        await FeedTimers.drain()
      }
      #expect(cards.sessions == [feed.id, pump.id])
      await FeedTimers.$system.withValue(cards.system(in: directory, eraseBlocked: blocked)) {
        let result = await env.timerAction(
          .stop, attributes: attributes(feed), local: store, enabled: { true }, switched: {})
        #expect(result == .saved)
        #expect(cards.sessions == (blocked ? [pump.id] : [feed.id, pump.id]))
      }
      #expect(try await env.journal.openTimerIDs() == [pump.id])
    }
  }

  @Test(arguments: [false, true])
  func interruptedEraseStillReconcilesLocalTimers(corrupt: Bool) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appending(path: "PhoneErase")
    let journal = Journal(url: url)
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let stop = CareEvent(kind: .nursingStop(startID: feed.id))
    let pump = CareEvent(kind: .pumpStart)
    try await journal.append(feed)
    try await journal.append(pump)
    let devices = PushDevices(
      load: { nil }, save: { _ in }, connect: { _ in throw AccountRequestError.unavailable })
    let erase = PhoneErase(
      directory: marker, flag: directory.appending(path: "erase-flag"), devices: devices,
      fenceSession: {}, logout: {}, clear: {})
    try erase.begin()
    if corrupt { try Data([0]).write(to: marker.appending(path: "pending.json")) }
    let cards = TimerCards()
    let publisher = SnapshotPublisher(
      write: { _ in Issue.record("Published a widget during interrupted erase") },
      reload: { Issue.record("Reloaded widgets during interrupted erase") })
    try await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, pump])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id, pump.id])
      try await PhoneErase.recordDirectory.withValue(marker) {
        try await journal.append(stop)
        let fresh = CareEvent(kind: .nursingStart(side: .right))
        try await journal.append(fresh)
        let events = try await journal.load()
        publisher.publish(events)
        publisher.publishTimers(events, localWrite: fresh)
        await publisher.finishPublication()
        #expect(events.map(\.id) == [feed.id, pump.id, stop.id, fresh.id])
        #expect(cards.sessions == [pump.id])
        #expect(cards.requests == 2)
      }
    }
  }

  @Test func signedOutWakeDropsOnlyTimersWithoutAnOpenLocalSession() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: url)
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let pump = CareEvent(kind: .pumpStart)
    try await journal.append(feed)
    let cards = TimerCards()
    try await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, pump])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id, pump.id])
      await PushWake.restoreTimerObservers(state: .signedIn, journal: journal)
      #expect(await PushWake.fetch(state: .signedIn, journal: journal) { .newData } == .newData)
      #expect(cards.sessions == [feed.id, pump.id])
      let fetched = await PushWake.fetch(state: .signedOut, journal: journal) {
        Issue.record("Signed-out wake tried to sync")
        return .failed
      }
      #expect(fetched == .noData)
      #expect(cards.sessions == [feed.id])
      try LocalErase.remove(url)
      await PushWake.restoreTimerObservers(state: .signedOut, journal: journal)
      #expect(cards.sessions.isEmpty)
      #expect(try LocalErase.isAbsent(url))
    }
  }
}

extension FeedTimerActionTests {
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
