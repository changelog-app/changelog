import Foundation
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
