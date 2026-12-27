import Foundation
import Synchronization
import Testing

@testable import Core

@MainActor
struct EraseTimerTests {
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var url: URL { directory.appending(path: "events.jsonl") }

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
      let id = feed.id.uuidString.lowercased()
      let attributes = FeedTimerAttributes(sessionID: id, byID: id)
      await FeedTimers.$system.withValue(cards.system(in: directory, eraseBlocked: blocked)) {
        let result = await env.timerAction(
          .stop, attributes: attributes, local: store, enabled: { true }, switched: {})
        #expect(result == .saved)
        #expect(cards.sessions == (blocked ? [pump.id] : [feed.id, pump.id]))
      }
      #expect(try await env.journal.openTimerIDs() == [pump.id])
    }
  }

  @Test(arguments: [false, true], [0, 4 * 60 * 60] as [TimeInterval])
  func interruptedEraseStillReconcilesLocalTimers(corrupt: Bool, age: TimeInterval) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appending(path: "PhoneErase")
    let journal = Journal(url: url)
    let now = Date.now
    let feed = CareEvent(date: now - 6 * 60 * 60, kind: .nursingStart(side: .left))
    let stop = CareEvent(date: now - 5 * 60 * 60, kind: .nursingStop(startID: feed.id))
    let next = CareEvent(date: now - age, kind: .nursingStart(side: .right))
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
    let reloads = Mutex(0)
    // The publisher works on its own queue, where the record's override has to be set again.
    let publisher = SnapshotPublisher(
      write: { _ in Issue.record("Published a widget during interrupted erase") },
      writePhone: { _ in Issue.record("Published phone state during interrupted erase") },
      reload: { reloads.withLock { $0 += 1 } },
      eraseBlocked: {
        PhoneErase.recordDirectory.withValue(marker) { SnapshotPublisher.live.eraseBlocked() }
      })
    try await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, pump])
      await FeedTimers.drain()
      #expect(cards.sessions == [feed.id, pump.id])
      try await PhoneErase.recordDirectory.withValue(marker) {
        try await journal.append(stop)
        try await journal.append(next)
        cards.outdate()
        let events = try await journal.load()
        publisher.publish(events)
        publisher.publishTimers(events, localWrite: next)
        await publisher.finishPublication()
        #expect(events.map(\.id) == [feed.id, pump.id, stop.id, next.id])
        #expect(cards.sessions == [pump.id])
        #expect(cards.requests == 2 && cards.updates == 0)
        #expect(reloads.withLock { $0 } == 1)
      }
      // The same journal without an erase: starts and updates both happen.
      FeedTimers.reconcile(try await journal.load())
      await FeedTimers.drain()
      #expect(cards.sessions == [pump.id, next.id])
      #expect(cards.requests == 3 && cards.updates == 1)
    }
  }

  enum Wake: CaseIterable { case push, scene }

  private func wake(_ wake: Wake, _ state: AccountState, _ journal: Journal) async {
    switch wake {
    case .scene: await PushWake.restoreTimerObservers(state: state, journal: journal)
    case .push:
      let result = await PushWake.fetch(state: state, journal: journal) {
        #expect(state == .signedIn, "Signed-out wake tried to sync")
        return .newData
      }
      #expect(result == (state == .signedIn ? .newData : .noData))
    }
  }

  @Test(arguments: Wake.allCases)
  func signedOutWakeDropsOnlyTimersWithoutAnOpenLocalSession(_ entry: Wake) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appending(path: "CareJournal")
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let feed = CareEvent(kind: .nursingStart(side: .left))
    let pump = CareEvent(kind: .pumpStart)
    try await journal.append(feed)
    let cards = TimerCards()
    try await FeedTimers.$system.withValue(cards.system(in: directory)) {
      FeedTimers.reconcile([feed, pump])
      await FeedTimers.drain()
      await wake(entry, .signedIn, journal)
      #expect(cards.sessions == [feed.id, pump.id])
      await wake(entry, .signedOut, journal)
      #expect(cards.sessions == [feed.id])
      try LocalErase.remove(folder)
      await wake(entry, .signedOut, journal)
      #expect(cards.sessions.isEmpty)
      #expect(try LocalErase.isAbsent(folder))
    }
  }
}
