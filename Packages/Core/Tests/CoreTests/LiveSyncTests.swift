import Foundation
import Testing

@testable import Core

private actor LiveStore: LiveSyncTransport {
  var rows: [SyncRow] = []
  var uploads: [UUID] = []
  var summaries: [SyncSummary] = []
  var lowerBounds: [Date?] = []
  var keys: [SyncCursor?] = []
  var failSummary = false
  var offline: SyncScope?
  var onPage: (@Sendable () async throws -> Void)?

  func add(_ row: SyncRow) { rows.append(row) }
  func startOutage() { failSummary = true }
  func disconnect(_ scope: SyncScope?) { offline = scope }
  func nextPage(_ action: @escaping @Sendable () async throws -> Void) { onPage = action }

  func upload(_ lines: [String], scope: SyncScope) throws -> SyncUploadReceipt {
    guard offline != scope else { throw SyncFailure.unavailable }
    let stored = try lines.map { line in
      let id = try #require(Journal.remoteID(line))
      uploads.append(id)
      if let row = rows.first(where: { $0.cursor.id == id }) { return row.line }
      let cursor = SyncCursor(createdAt: Date(timeIntervalSince1970: 1), id: id)
      rows.append(SyncRow(cursor: cursor, line: " " + line))
      return " " + line
    }
    return SyncUploadReceipt(scope: scope, storedLines: stored, serverTime: .now)
  }

  func page(
    scope: SyncScope, since: Date?, after: SyncCursor?, limit: Int
  ) async throws -> SyncPage {
    guard offline != scope else { throw SyncFailure.unavailable }
    lowerBounds.append(since)
    keys.append(after)
    let action = onPage
    onPage = nil
    try await action?()
    let matches = rows.filter { row in
      since.map { row.cursor.createdAt >= $0 } != false && after.map { row.cursor > $0 } != false
    }.sorted { $0.cursor < $1.cursor }
    return SyncPage(scope: scope, rows: Array(matches.prefix(limit)))
  }

  func putSummary(_ summary: SyncSummary, scope: SyncScope) throws {
    guard offline != scope else { throw SyncFailure.unavailable }
    summaries.append(summary)
    if failSummary {
      failSummary = false
      throw SyncFailure.unavailable
    }
  }
}

private func row(_ number: Int, at timestamp: TimeInterval = 10) throws -> SyncRow {
  let suffix = String(format: "%012d", number)
  let id = try #require(UUID(uuidString: "abcdef00-0000-4000-8000-\(suffix)"))
  let cursor = SyncCursor(createdAt: Date(timeIntervalSince1970: timestamp), id: id)
  let event = CareEvent(
    id: id, date: cursor.createdAt, kind: .diaper(.wet), by: SyncSession.partnerID)
  let line = try #require(String(data: try Journal.line(for: event), encoding: .utf8))
  return SyncRow(cursor: cursor, line: line)
}

struct LiveSyncTests {
  private let scope = SyncScope(accountID: UUID(), logID: UUID())

  private func session(
    _ journal: Journal, _ store: LiveStore, scope: SyncScope? = nil
  ) throws -> SyncSession {
    try .live(
      journal: journal, transport: store, scope: scope ?? self.scope, caregiverID: SyncSession.youID
    )
  }

  @Test func endingSharingForgetsOnlyThatScopesCheckpoint() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      let other = SyncScope(accountID: UUID(), logID: scope.logID)
      let event = try row(1)
      try await journal.mergeScoped([event.line], scope: scope, cursor: event.cursor)
      try await journal.recordSync(other)
      let bytes = try Data(contentsOf: url)
      #expect(try await journal.scopedState(scope).confirmed.contains(event.cursor.id))

      try await journal.clearSyncState(scope)
      try await journal.clearSyncState(scope)
      let cleared = try await journal.scopedState(scope)
      #expect(cleared.cursor == nil && cleared.confirmed.isEmpty)
      #expect(try await journal.scopedState(other).lastSync != nil)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func enrolledPhonesConvergeAfterLiveDeliveryAndOfflineReply() async throws {
    try await withJournalFile { url in
      let store = LiveStore()
      let first = try session(Journal(practiceURL: url, readBack: nil), store)
      let peerScope = SyncScope(accountID: UUID(), logID: scope.logID)
      let peerURL = url.deletingLastPathComponent().appendingPathComponent("peer/events.jsonl")
      let peer = try SyncSession.live(
        journal: Journal(practiceURL: peerURL, readBack: nil), transport: store,
        scope: peerScope, caregiverID: UUID())
      try await first.prepare()
      try await peer.prepare()
      let milk = CareEvent(kind: .bottle(amount: nil), by: first.caregiverID)
      #expect(try await first.appendPractice(milk) == .saved)
      #expect(try await first.synchronize().status(for: milk.id) == .synced)
      let inserted = try #require(await store.rows.first { $0.cursor.id == milk.id })
      try await peer.receive(inserted, scope: peerScope)
      #expect(try await peer.liveEvents().contains(milk))

      await store.disconnect(peerScope)
      let wet = CareEvent(kind: .diaper(.wet), by: peer.caregiverID)
      #expect(try await peer.appendPractice(wet) == .saved)
      #expect(try await peer.synchronize().pendingIDs == [wet.id])
      #expect(try await !first.liveEvents().contains(wet))
      await store.disconnect(nil)
      #expect(try await peer.synchronize().status(for: wet.id) == .synced)
      #expect(try await first.synchronize().status(for: wet.id) == .synced)
      #expect(try await first.liveEvents() == peer.liveEvents())
      #expect(await store.uploads == [milk.id, wet.id])
    }
  }

  @Test func summaryRetrySurvivesRestartWithoutReupload() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      let store = LiveStore()
      let first = try session(journal, store)
      try await first.prepare()
      let own = CareEvent(kind: .diaper(.mixed), by: first.caregiverID)
      #expect(try await first.appendPractice(own) == .saved)
      #expect(try await journal.scopedState(scope).summaryRevision != nil)
      await store.startOutage()
      #expect(try await first.synchronize().pendingCount == 0)
      let outage = try await first.diagnostics()
      #expect(outage.status == .failed && outage.serverMaybePaused)
      #expect(outage.lastErrorCode == "unavailable")
      #expect(await store.summaries.first?.lastDiaperAtMs == CareEvent.milliseconds(own.date))
      #expect(await store.summaries.first?.lastFeedAtMs == nil)
      let uploaded = await store.uploads
      #expect(uploaded == [own.id])
      let relaunch = try session(Journal(practiceURL: url, readBack: nil), store)
      #expect(try await relaunch.diagnostics().status == .waiting)
      let next = CareEvent(kind: .bottle(amount: nil), by: relaunch.caregiverID)
      #expect(try await relaunch.appendPractice(next) == .saved)
      await store.nextPage { throw SyncFailure.unavailable }
      let partial = try await relaunch.synchronize(only: [])
      #expect(partial.pendingIDs == [next.id] && partial.catchUpFailed)
      #expect(await store.summaries.count == 1)
      #expect(try await journal.scopedState(scope).summaryRevision != nil)
      try await relaunch.synchronize(only: [])
      #expect(await store.summaries.count == 2)
      #expect(await store.summaries.last?.lastFeedAtMs == nil)
      #expect(await store.uploads == uploaded)
      let previousStamp = try #require(await store.summaries.last?.stamp)
      try await relaunch.synchronize()
      try await relaunch.synchronize()
      let recovered = try await relaunch.diagnostics()
      #expect(recovered.status == .synced && recovered.lastSync != nil)
      #expect(await store.summaries.count == 3)
      #expect(await store.summaries.last?.lastFeedAtMs == CareEvent.milliseconds(next.date))
      #expect(try #require(await store.summaries.last?.stamp) > previousStamp)
      #expect(await store.uploads == uploaded + [next.id])
    }
  }

  @Test func conflictIsTerminalOnlyForItsAccountAndLog() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      let store = LiveStore()
      let live = try session(journal, store)
      let collision = try row(1)
      let own = CareEvent(id: collision.cursor.id, kind: .diaper(.dirty), by: live.caregiverID)
      try await journal.append(own)
      await store.add(collision)
      #expect(try await live.synchronize().status(for: own.id) == .failed)
      let next = CareEvent(kind: .bottle(amount: nil), by: live.caregiverID)
      try await journal.append(next)
      try await live.synchronize()
      #expect(await store.summaries.last?.lastFeedAtMs == CareEvent.milliseconds(next.date))
      #expect(try await journal.load().contains(own))
      #expect(await store.uploads == [own.id, next.id])
      #expect(try await live.diagnostics().integrityConflictCount == 1)
      for another in [
        SyncScope(accountID: UUID(), logID: scope.logID),
        SyncScope(accountID: scope.accountID, logID: UUID()),
      ] {
        let switched = try session(journal, store, scope: another)
        let diagnostic = try await switched.diagnostics()
        #expect(diagnostic.integrityConflictCount == 0 && diagnostic.pendingCount == 2)
        #expect(try await journal.scopedState(another).cursor == nil)
      }
    }
  }

  @Test func realtimeCannotSkipBacklogAndRewindUsesVerifiedKeyset() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      let store = LiveStore()
      let live = try session(journal, store)
      for index in 1...501 { try await store.add(row(index)) }
      try await live.prepare()
      let own = CareEvent(kind: .diaper(.mixed), by: live.caregiverID)
      try await journal.append(own)
      let newest = try row(502, at: 90)
      await store.nextPage {
        try await live.receive(newest, scope: scope)
        #expect(try await journal.scopedState(scope).cursor == nil)
      }
      try await live.synchronize()
      let highWater = try row(501).cursor
      #expect(try await journal.scopedState(scope).cursor == highWater)
      #expect(await store.keys.count == 2)
      #expect(await store.uploads == [own.id])
      let late = try row(503, at: 5)
      await store.add(late)
      try await live.synchronize()
      #expect(await store.lowerBounds.last == highWater.createdAt.addingTimeInterval(-5))
      let events = try await journal.load()
      #expect(events.contains { $0.id == newest.cursor.id })
      #expect(events.contains { $0.id == late.cursor.id })
      #expect(events.count == 506)
    }
  }

  @Test func readBackFailureLeavesCursorBehindUnverifiedPage() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url) { path, offset in
        if offset != 0 { throw JournalError.verificationFailed }
        return try Data(contentsOf: path)
      }
      let store = LiveStore()
      let live = try session(journal, store)
      let peer = try row(1)
      await store.add(peer)
      #expect(try await live.synchronize().catchUpFailed)
      #expect(try await journal.scopedState(scope).cursor == nil)
      let reopened = try session(Journal(practiceURL: url, readBack: nil), store)
      #expect(try await !reopened.synchronize().catchUpFailed)
      #expect(try await journal.scopedState(scope).cursor == peer.cursor)
      #expect(try await journal.load().filter { $0.id == peer.cursor.id }.count == 1)
    }
  }

  @Test func invalidationDropsLatePageAndRealJournalNeverOpens() async throws {
    try await withJournalFile { url in
      let store = LiveStore()
      #expect(throws: SyncSessionError.realDataBlocked) { try session(Journal(url: url), store) }
      #expect(!FileManager.default.fileExists(atPath: url.path))
      let journal = Journal(practiceURL: url, readBack: nil)
      let live = try session(journal, store)
      let remote = try row(9)
      await store.add(remote)
      await store.nextPage { await live.invalidate() }
      await #expect(throws: CancellationError.self) { try await live.synchronize() }
      try await live.receive(remote, scope: scope)
      await #expect(throws: CancellationError.self) {
        try await live.appendPractice(CareEvent(kind: .diaper(.wet), by: live.caregiverID))
      }
      await #expect(throws: CancellationError.self) { try await live.liveEvents() }
      #expect(try await journal.load().allSatisfy { $0.id != remote.cursor.id })
      #expect(try await journal.scopedState(scope).cursor == nil)
      await #expect(throws: CancellationError.self) { try await live.synchronize() }
    }
  }

  @Test func clockWarningNeedsTwoConsecutiveGapsOverThreshold() {
    var skew = ClockSkewMonitor()
    let now = Date()
    for (gap, expected) in [
      (121.0, false), (-120.0, false), (-121.0, false), (121.0, true), (0.0, false),
    ] {
      skew.record(serverTime: now.addingTimeInterval(gap), arrival: now)
      #expect(skew.warning == expected)
    }
  }

  @Test func eraseDuringCatchUpDoesNotRecreateFilesOrStopAnotherPhone() async throws {
    try await withJournalFile { url in
      let folder = url.deletingLastPathComponent()
      let erased = folder.appendingPathComponent("first")
      let other = folder.appendingPathComponent("second/events.jsonl")
      let store = LiveStore()
      let first = try session(
        Journal(practiceURL: erased.appendingPathComponent("events.jsonl"), readBack: nil), store)
      let second = try session(Journal(practiceURL: other, readBack: nil), store)
      let event = try row(9)
      await store.add(event)
      await store.nextPage {
        await first.invalidate()
        try LocalErase.remove(erased)
      }
      await #expect(throws: CancellationError.self) { try await first.synchronize() }
      try await first.receive(event, scope: scope)
      try LocalErase.verifyAbsent([erased])
      try await second.synchronize()
      #expect(try await second.liveEvents().contains { $0.id == event.cursor.id })
      #expect(throws: JournalError.verificationFailed) {
        try LocalErase.verifyAbsent([erased, other])
      }
    }
  }
}
