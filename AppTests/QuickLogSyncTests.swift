import Foundation
import Synchronization
import Testing

@testable import Core

private actor PracticeSpy: SyncTransport {
  let endpoint: any SyncTransport
  private(set) var uploads: [[UUID]] = []
  private var onUpload: (@MainActor @Sendable () async -> Void)?

  init(hub: InMemorySyncHub) { endpoint = hub.endpoint(phone: SyncSession.youID) }

  func observeNextUpload(_ inspect: @escaping @MainActor @Sendable () async -> Void) {
    onUpload = inspect
  }

  func upload(_ lines: [String]) async throws -> Set<UUID> {
    uploads.append(
      try lines.map { try JSONDecoder().decode(CareEvent.self, from: Data($0.utf8)).id })
    let inspect = onUpload
    onUpload = nil
    await inspect?()
    return try await endpoint.upload(lines)
  }

  func catchUp(after cursor: SyncCursor?) async throws -> SyncBatch {
    try await endpoint.catchUp(after: cursor)
  }

  func membership(logID: UUID) async throws -> MembershipStatus {
    try await endpoint.membership(logID: logID)
  }
  func leave(logID: UUID, joinID: UUID) async throws {
    try await endpoint.leave(logID: logID, joinID: joinID)
  }
  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await endpoint.removeMember(logID: logID, userID: userID, joinID: joinID)
  }
  func endSharing(logID: UUID) async throws { try await endpoint.endSharing(logID: logID) }
  func deleteLog(logID: UUID) async throws { try await endpoint.deleteLog(logID: logID) }
}

@MainActor
struct QuickLogSyncTests {
  private func directory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  }
}
extension QuickLogSyncTests {
  @Test(arguments: [false, true], [false, true])
  func stoppingAnOlderTimerGetsFreshGrace(pumping: Bool, hasStartTime: Bool) async throws {
    let (hub, directory) = (InMemorySyncHub(), directory())
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: hub)
    let store = QuickLogStore(session: try .practice(directory: directory, transport: spy))
    await store.refresh()
    let start = CareEvent(
      date: .now.addingTimeInterval(-120), kind: pumping ? .pumpStart : .nursingStart(side: .left))
    await hub.failNextUpload()
    #expect(await store.save(start))
    await store.syncTask?.value
    #expect(store.aggregateSyncStatus == .failed)
    #expect(store.pendingForDisplay.contains(start.id) && !store.unsentEntry(start.id).pending)
    store.recentSyncSaves[start.id] = hasStartTime ? start.date : nil
    let stop = CareEvent(
      kind: pumping ? .pumpStop(startID: start.id) : .nursingStop(startID: start.id))
    await spy.observeNextUpload {
      let unsent = store.unsentEntry(start.id)
      #expect(unsent.pending && unsent.savedAt == store.recentSyncSaves[stop.id])
      #expect(!UnsentEntryIndicator.isVisible(savedAt: unsent.savedAt, now: stop.date + 9))
    }
    #expect(await store.save(stop))
    await store.syncTask?.value
    #expect(!store.unsentEntry(start.id).pending)
  }

  @Test func unconfirmedPastFeedRetriesAndUploadsBothEventsTogether() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: InMemorySyncHub())
    let armed = Mutex(false)
    let session = try SyncSession.practice(directory: directory, transport: spy) { url, offset in
      if armed.withLock({ $0 }) { return Data() }
      let reader = try FileHandle(forReadingFrom: url)
      defer { try? reader.close() }
      try reader.seek(toOffset: offset)
      return try reader.readToEnd() ?? Data()
    }
    let store = QuickLogStore(session: session)
    await store.refresh()
    let uploads = await spy.uploads.count
    let original = try await session.journal.load()
    armed.withLock { $0 = true }
    #expect(await !store.savePastFeed(side: .both, duration: 120, endingAt: .now))
    #expect(store.hasPendingPastFeed)
    let pending = try #require(store.failures.first)
    let landed = try await session.journal.load()
    let stop = try #require(landed.last)
    #expect(Array(landed.dropFirst(original.count)) == [pending, stop])
    #expect(stop.kind == .nursingStop(startID: pending.id))
    #expect(store.summary?.openNursing == nil)
    await store.retrySync()
    #expect(await spy.uploads.count == uploads)
    armed.withLock { $0 = false }
    #expect(await store.retry(pending.id))
    #expect(!store.hasPendingPastFeed)
    #expect(store.banner == .saved(pending))
    await store.syncTask?.value
    #expect(await spy.uploads.dropFirst(uploads) == [[pending.id, stop.id]])
    #expect(try await session.journal.load() == landed)
    #expect(store.syncStatus(for: pending.id) == .synced)
  }

  @Test func recoveryAppendsMissingPastFeedWithOriginalIDs() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: InMemorySyncHub())
    let session = try SyncSession.practice(directory: directory, transport: spy)
    try await session.prepare()
    let original = try await session.journal.load()
    let end = Date.now.addingTimeInterval(-60)
    let start = CareEvent(
      date: end.addingTimeInterval(-120), kind: .nursingStart(side: .both),
      by: session.caregiverID)
    let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id), by: start.by)

    let (result, snapshot) = try await QuickLogStore.commitPastFeed(
      start: start, stop: stop, recovering: true, journal: session.journal, publisher: .disabled)

    #expect(result == .saved)
    let expected = original + [start, stop]
    #expect(snapshot?.history.events == expected)
    #expect(snapshot?.summary.openNursing == nil)
    #expect(try await session.journal.load() == expected)
  }

  @Test func recoveryRejectsMismatchedPastFeedStopWithSameID() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: InMemorySyncHub())
    let session = try SyncSession.practice(directory: directory, transport: spy)
    try await session.prepare()
    let end = Date.now.addingTimeInterval(-60)
    let start = CareEvent(
      date: end.addingTimeInterval(-120), kind: .nursingStart(side: .right),
      by: session.caregiverID)
    let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id), by: start.by)
    let differentStop = CareEvent(
      id: stop.id, date: end.addingTimeInterval(-1), kind: stop.kind, by: stop.by)
    try await session.journal.appendPastFeed(start: start, stop: differentStop)
    let original = try await session.journal.load()

    await #expect(throws: JournalError.verificationFailed) {
      try await QuickLogStore.commitPastFeed(
        start: start, stop: stop, recovering: true, journal: session.journal, publisher: .disabled)
    }

    #expect(try await session.journal.load() == original)
  }
}

extension QuickLogSyncTests {
  @Test func verifiedSavePrecedesUploadAndRetryChangesOnlySyncState() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hub = InMemorySyncHub()
    let spy = PracticeSpy(hub: hub)
    let session = try SyncSession.practice(directory: directory, transport: spy)
    let widgetCalls = Mutex(0)
    let widget = SnapshotPublisher(
      write: { _ in widgetCalls.withLock { $0 += 1 } },
      reload: { widgetCalls.withLock { $0 += 1 } })
    let store = QuickLogStore(source: .practice(session), widgetPublisher: widget)
    #expect(store.aggregateSyncStatus == nil)
    await store.refresh()
    let partner = try #require(store.entries.first?.id)
    let draft = CareEvent(kind: .diaper(.mixed))
    let saved = CareEvent(id: draft.id, date: draft.date, kind: draft.kind, by: session.caregiverID)
    await spy.observeNextUpload {
      #expect(store.banner == .saved(saved))
      #expect(store.syncStatus(for: saved.id) == .waiting)
      let unsent = store.unsentEntry(saved.id)
      #expect(unsent.pending)
      #expect(!UnsentEntryIndicator.isVisible(savedAt: unsent.savedAt, now: .now))
      #expect(RowSync(saved.id, in: store)?.subtitle() == "by you.")
    }
    await hub.failNextUpload()
    #expect(await store.save(draft))
    await store.syncTask?.value
    #expect(await spy.uploads.last == [saved.id])
    #expect(store.banner == .saved(saved))
    #expect(store.syncStatus(for: partner) == .synced)
    #expect(store.attribution(for: partner) == "Partner")
    #expect(store.syncStatus(for: saved.id) == .failed)
    #expect(store.attribution(for: saved.id) == "you")
    #expect(RowSync(saved.id, in: store)?.subtitle() == "by you.")
    #expect(store.unsentEntry(saved.id).pending)
    #expect(!store.unsentEntry(partner).pending)
    #expect(store.pendingSyncCount == 1)
    #expect(store.aggregateSyncStatus == .failed)

    await hub.failNextCatchUp()
    await store.retrySync()
    #expect(store.catchUpFailed)
    #expect(store.aggregateSyncStatus == .synced)
    #expect(store.syncStatus(for: saved.id) == .synced)
    #expect(RowSync(saved.id, in: store)?.subtitle() == "by you.")
    #expect(!store.unsentEntry(saved.id).pending)
    #expect(store.pendingSyncCount == 0)
    #expect(store.savedCount == 1)
    #expect(store.failedCount == 0)
    #expect(store.banner == .saved(saved))
    #expect(widgetCalls.withLock { $0 } == 0)
  }

  @Test func relaunchResendsOnlyPendingOnRefresh() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hub = InMemorySyncHub()
    let spy = PracticeSpy(hub: hub)
    let draft = CareEvent(kind: .bottle(amount: nil))
    do {
      let session = try SyncSession.practice(directory: directory, transport: spy)
      let store = QuickLogStore(session: session)
      await store.refresh()
      await hub.failNextUpload()
      #expect(await store.save(draft))
      await store.syncTask?.value
      #expect(store.syncStatus(for: draft.id) == .failed)
    }
    let uploads = await spy.uploads.count
    let session = try SyncSession.practice(directory: directory, transport: spy)
    let store = QuickLogStore(session: session)
    await store.refresh()
    #expect(await spy.uploads.dropFirst(uploads) == [[draft.id]])
    #expect(store.syncStatus(for: draft.id) == .synced)
    #expect(store.savedCount == 0)
    #expect(store.banner == nil)
  }

  @Test func partnerCatchUpUpdatesPracticeSummaryWithoutTouchingLocalWidget() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let snapshots = Mutex([WidgetSnapshot]())
    let reloads = Mutex(0)
    let widget = SnapshotPublisher(
      write: { snapshot in snapshots.withLock { $0.append(snapshot) } },
      reload: { reloads.withLock { $0 += 1 } })

    let local = Journal(url: directory.appending(path: "local/events.jsonl"))
    let feed = CareEvent(kind: .bottle(amount: nil))
    try await local.append(feed)
    await QuickLogStore(journal: local, publisher: widget).refresh()
    widget.queue.sync {}
    let original = try #require(snapshots.withLock { $0.first })
    #expect(original.lastFeedStart == feed.date)

    let hub = InMemorySyncHub()
    let first = try SyncSession.practice(
      directory: directory.appending(path: "a"), transport: hub.endpoint(phone: SyncSession.youID))
    let second = try SyncSession.practice(
      directory: directory.appending(path: "b"),
      transport: hub.endpoint(phone: SyncSession.partnerID),
      caregiverID: SyncSession.partnerID)
    let store = QuickLogStore(source: .practice(first), widgetPublisher: widget)
    let partner = QuickLogStore(source: .practice(second), widgetPublisher: widget)
    await store.refresh()
    await partner.refresh()
    let start = CareEvent(kind: .nursingStart(side: .left))
    #expect(await partner.save(start))
    await partner.syncTask?.value
    #expect(store.summary?.openNursing == nil)
    await store.retrySync()
    #expect(store.summary?.openNursing?.id == start.id)
    #expect(store.attribution(for: start.id) == "Partner")
    widget.queue.sync {}
    #expect(store.syncStatus(for: start.id) == .synced)
    #expect(snapshots.withLock { $0 } == [original])
    #expect(reloads.withLock { $0 } == 1)
  }

  @Test func secondSaveCanFinishWhileFirstUploadIsInFlight() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: InMemorySyncHub())
    let session = try SyncSession.practice(directory: directory, transport: spy)
    let store = QuickLogStore(session: session)
    await store.refresh()
    let uploads = await spy.uploads.count
    let first = CareEvent(kind: .diaper(.mixed))
    let second = CareEvent(kind: .bottle(amount: nil))
    await spy.observeNextUpload {
      #expect(await store.save(second))
      #expect(store.pendingSyncCount == 2)
    }
    #expect(await store.save(first))
    await store.syncTask?.value
    await store.retrySync()
    #expect(await spy.uploads.dropFirst(uploads) == [[first.id], [second.id]])
    #expect(store.savedCount == 2)
    #expect(store.aggregateSyncStatus == .synced)
    #expect(store.entries.contains { $0.id == second.id })
  }

  @Test func failedReadBackNeverUploadsUntilLocallyConfirmed() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spy = PracticeSpy(hub: InMemorySyncHub())
    let armed = Mutex(false)
    let session = try SyncSession.practice(directory: directory, transport: spy) { url, offset in
      if armed.withLock({ $0 }) { return Data() }
      let reader = try FileHandle(forReadingFrom: url)
      defer { try? reader.close() }
      try reader.seek(toOffset: offset)
      return try reader.readToEnd() ?? Data()
    }
    let store = QuickLogStore(session: session)
    await store.refresh()
    let uploads = await spy.uploads
    armed.withLock { $0 = true }
    let draft = CareEvent(kind: .diaper(.wet))
    #expect(await !store.save(draft))
    await store.retrySync()
    #expect(await spy.uploads == uploads)
    #expect(store.savedCount == 0)
    #expect(store.banner == nil)
    #expect(store.failures.map(\.id) == [draft.id])
    #expect(await store.retry(draft.id))
    await store.syncTask?.value
    #expect(await spy.uploads.dropFirst(uploads.count) == [[draft.id]])
    #expect(store.syncStatus(for: draft.id) == .synced)
  }

  @Test func partnerStopWritesNothingOnStalePhone() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hub = InMemorySyncHub()
    let first = try SyncSession.practice(
      directory: directory.appending(path: "a"), transport: hub.endpoint(phone: SyncSession.youID))
    let second = try SyncSession.practice(
      directory: directory.appending(path: "b"),
      transport: hub.endpoint(phone: SyncSession.partnerID),
      caregiverID: SyncSession.partnerID)
    let store = QuickLogStore(session: first)
    let partner = QuickLogStore(session: second)
    await store.refresh()
    #expect(await store.save(.nursingStart(side: .left)))
    await store.syncTask?.value
    await partner.refresh()
    let start = try #require(partner.summary?.openNursing)
    let stop = CareEvent(kind: .nursingStop(startID: start.id))
    #expect(await partner.save(stop))
    await partner.syncTask?.value
    await store.refresh()
    #expect(store.summary?.openNursing == nil)
    #expect(store.attribution(for: start.id) == "you")
    #expect(store.endedAttribution(for: start.id) == "Partner")
    let history = try await first.journal.load()
    #expect(await !store.save(.nursingStop(startID: start.id)))
    #expect(store.banner == .alreadyStopped(by: "Partner", at: stop.date))
    #expect(store.savedCount == 1)
    #expect(store.failedCount == 0)
    #expect(try await first.journal.load() == history)
  }

  @Test func localJournalHasNoSyncMetadata() async throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let event = CareEvent(kind: .diaper(.dirty), by: SyncSession.partnerID)
    try await journal.append(event)
    let store = QuickLogStore(
      journal: journal, publisher: SnapshotPublisher(write: { _ in }, reload: {}))
    await store.refresh()
    #expect(store.attribution(for: event.id) == nil)
    #expect(store.syncStatus(for: event.id) == nil)
    #expect(store.aggregateSyncStatus == nil)
  }
}
