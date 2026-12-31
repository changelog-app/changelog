import Foundation
import Synchronization
import Testing

@testable import Core

final class TimerCards: Sendable {
  private struct State {
    var cards: [String: (FeedTimerAttributes, FeedTimerSystem.Content)] = [:]
    var requests = 0
    var updates = 0
    var authorizationChecks = 0
    var enabled = true
    var authorized = true
  }

  private let state = Mutex(State())
  var sessions: Set<UUID> {
    state.withLock { Set($0.cards.keys.compactMap(UUID.init(uuidString:))) }
  }
  var sides: [Side?] { state.withLock { $0.cards.values.map(\.1.state.side) } }
  var staleDates: [Date?] { state.withLock { $0.cards.values.map(\.1.staleDate) } }
  var requests: Int { state.withLock { $0.requests } }
  var updates: Int { state.withLock { $0.updates } }
  var authorizationChecks: Int { state.withLock { $0.authorizationChecks } }

  func setEnabled(_ enabled: Bool) { state.withLock { $0.enabled = enabled } }
  /// Every card now differs from its session, so an ordinary pass updates it.
  func outdate() {
    state.withLock { state in
      state.cards = state.cards.mapValues { attributes, content in
        (attributes, FeedTimerSystem.Content(state: content.state, staleDate: .distantPast))
      }
    }
  }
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
      all: {
        let cards = self.state.withLock { $0.cards }
        return cards.map { id, card in
          FeedTimerSystem.Card(
            id: id, attributes: card.0, content: card.1,
            dismiss: { self.state.withLock { $0.cards[id] = nil } },
            update: { content in
              self.state.withLock {
                $0.updates += 1
                $0.cards[id]?.1 = content
              }
            })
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
    let other = CareEvent(kind: .nursingStart(side: .right))
    await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, other])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id, other.id])
      cards.setEnabled(false)
      FeedTimers.preferenceChanged(enabled: false, events: [feed, other])
      await FeedTimers.drain()
      #expect(cards.sessions.isEmpty)

      let next = CareEvent(kind: .nursingStart(side: .left))
      let events = [feed, other, CareEvent(kind: .nursingStop(startID: other.id)), next]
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

  /// A card an older version left behind.
  @Test func oldPumpCardEndsWhileNursingStays() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cards = TimerCards()
    let system = cards.system(in: directory)
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let pump = CareEvent(kind: .pumpStart)
    let state = FeedTimerAttributes.ContentState(startedAtMs: 0, endedAtMs: nil)
    _ = try system.request(attributes(pump), .init(state: state, staleDate: nil))
    await FeedTimers.$system.withValue(system) {
      FeedTimers.reconcile([feed])
      await FeedTimers.drain()
      FeedTimers.reconcile([pump, feed])
      await FeedTimers.drain()
    }
    #expect(cards.sessions == [feed.id])
  }

  @Test func offEndsPracticeCardWithoutRememberingIt() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cards = TimerCards()
    let system = cards.system(in: directory)
    let state = FeedTimerAttributes.ContentState(startedAtMs: 0, endedAtMs: nil)
    _ = try system.request(
      FeedTimerAttributes(sessionID: UUID().uuidString, byID: UUID().uuidString),
      .init(state: state, staleDate: nil))
    await FeedTimers.$system.withValue(system) {
      cards.setEnabled(false)
      FeedTimers.preferenceChanged(enabled: false, events: [])
      await FeedTimers.drain()
    }
    #expect(cards.sessions.isEmpty)
    #expect(system.visibility.update { $0.skipped }.isEmpty)
  }

  /// Practice sharing is gone. Its cards name the caregiver, a real one names its own session.
  @Test func oldPracticeCardGoesWhileARealTimerStays() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cards = TimerCards()
    let system = cards.system(in: directory)
    let real = CareEvent(kind: .nursingStart(side: .left))
    let old = UUID()
    let state = FeedTimerAttributes.ContentState(startedAtMs: 0, endedAtMs: nil)
    _ = try system.request(
      FeedTimerAttributes(sessionID: old.uuidString, byID: UUID().uuidString),
      .init(state: state, staleDate: nil))
    await FeedTimers.$system.withValue(system) {
      FeedTimers.reconcile([real])
      await FeedTimers.drain()
      #expect(cards.sessions == [real.id, old])
      await FeedTimers.clear(practice: true)
    }
    #expect(cards.sessions == [real.id])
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

  @Test func coldStopTargetsOnlyTappedTimerAndFinishesAnOldPump() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: url)
    let pump = CareEvent(kind: .pumpStart)
    let feed = CareEvent(kind: .nursingStart(side: .both))
    try await journal.appendUnchecked(pump)
    try await journal.append(feed)
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    let stop = await store.performTimerAction(
      .stop, attributes: attributes(pump), enabled: { true }, switched: {})
    #expect(stop == .ignored)
    #expect(
      store.entries.first { $0.id == pump.id }?.value
        == .pump(end: pump.date, amount: nil, duration: nil))
    #expect(store.summary?.openNursing?.id == feed.id)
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

  @Test func savedSwitchReplacedInTheAppDoesNotCountForTheNextTap() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let feed = CareEvent(kind: .nursingStart(side: .left))
    try await Journal(url: url).append(feed)
    let unreadable = Mutex(true)
    let journal = Journal(url: url) { file, offset in
      guard !unreadable.withLock({ $0 }) else { return Data() }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      try handle.seek(toOffset: offset)
      return try handle.readToEnd() ?? Data()
    }
    let store = QuickLogStore(journal: journal, publisher: .disabled)
    var confirmations = 0
    func tap() async -> FeedTimerAction.Outcome {
      await store.performTimerAction(
        .switchSide, attributes: attributes(feed), enabled: { true },
        switched: { confirmations += 1 })
    }
    #expect(await tap() == .ignored)
    unreadable.withLock { $0 = false }
    #expect(await store.save(.nursingSwitch(startID: feed.id, side: .left)))
    #expect(await tap() == .saved)
    #expect(confirmations == 1)
    #expect(
      try await journal.load().map(\.kind) == [
        feed.kind, .nursingSwitch(startID: feed.id, side: .right),
        .nursingSwitch(startID: feed.id, side: .left),
        .nursingSwitch(startID: feed.id, side: .right),
      ])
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
