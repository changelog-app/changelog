import Foundation
import Testing

@testable import Core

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

  /// A finished Add. Only that lets a journal sync.
  private func joined(_ journal: Journal, scope: SyncScope? = nil) async throws -> Journal {
    let scope = scope ?? self.scope
    try await journal.finishJoin(
      logID: scope.logID, joinID: SyncSession.youID, choice: .add, summary: journal.joinSummary(),
      arrived: .init(lines: []), scope: scope)
    return journal
  }

  private func session(
    _ journal: Journal, _ store: LiveStore, scope: SyncScope? = nil
  ) throws -> SyncSession {
    try .live(
      journal: journal, transport: store, scope: scope ?? self.scope, caregiverID: SyncSession.youID
    )
  }
}

extension LiveSyncTests {
  @Test func onlyConfirmedAbsenceEndsSync() async throws {
    try await withJournalFile { url in
      let store = LiveStore()
      let journal = try await joined(Journal(url: url))
      let live = try session(journal, store)
      let partner = try row(1)
      await store.add(partner)
      try await live.synchronize()
      let saved = try await journal.scopedState(scope)
      let local = CareEvent(kind: .diaper(.wet), by: live.caregiverID)
      _ = try await journal.append(local)
      let bytes = try Data(contentsOf: url)

      for failure in [SyncFailure.unavailable, .authentication] {
        await store.failMembership(failure)
        let report = try await live.synchronize()
        #expect(!report.sharingEnded && report.aggregate == .failed)
        #expect(report.pendingIDs.contains(local.id))
        #expect(try await live.diagnostics().lastErrorCode == failure.rawValue)
        let kept = try await journal.scopedState(scope)
        #expect(kept.confirmed == saved.confirmed && kept.cursor == saved.cursor)
      }
      await store.failMembership(nil)
      await store.leave()
      #expect(try await live.synchronize().sharingEnded)
      let cleared = try await journal.scopedState(scope)
      #expect(cleared.confirmed.isEmpty && cleared.cursor == nil && cleared.lastSync == nil)
      #expect(try await live.synchronize().sharingEnded)
      #expect(await store.uploads.isEmpty)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }
}

extension LiveSyncTests {
  @Test func endingSharingForgetsOnlyThatScopesCheckpoint() async throws {
    try await withJournalFile { url in
      let journal = try await joined(Journal(url: url))
      let other = SyncScope(accountID: UUID(), logID: scope.logID)
      let event = try row(1)
      try await journal.mergeScoped(
        ArrivedUploads(
          uploads: [ArrivedUpload(position: event.cursor, lines: [event.line])],
          needsUpdate: false), scope: scope, author: SyncSession.youID)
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
      let own = try await joined(Journal(url: url))
      let first = try session(own, store)
      let peerScope = SyncScope(accountID: UUID(), logID: scope.logID)
      let peerURL = url.deletingLastPathComponent().appendingPathComponent("peer/events.jsonl")
      let theirs = try await joined(Journal(url: peerURL), scope: peerScope)
      let peer = try session(theirs, store, scope: peerScope)
      try await first.prepare()
      try await peer.prepare()
      let milk = CareEvent(kind: .bottle(amount: nil), by: first.caregiverID)
      #expect(try await own.append(milk) == .saved)
      #expect(try await first.synchronize().status(for: milk.id) == .synced)
      try await peer.synchronize()
      #expect(try await peer.liveEvents().contains(milk))

      await store.disconnect(peerScope)
      let wet = CareEvent(kind: .diaper(.wet), by: peer.caregiverID)
      #expect(try await theirs.append(wet) == .saved)
      #expect(try await peer.synchronize().pendingIDs == [wet.id])
      #expect(try await !first.liveEvents().contains(wet))
      await store.disconnect(nil)
      #expect(try await peer.synchronize().status(for: wet.id) == .synced)
      #expect(try await first.synchronize().status(for: wet.id) == .synced)
      #expect(try await first.liveEvents() == peer.liveEvents())
      #expect(await store.uploads == [milk.id, wet.id])
    }
  }

  /// The others' widgets wait for a box. Nobody has to do anything, and the entry is through.
  @Test func owedBoxSurvivesRestartWithoutReupload() async throws {
    try await withJournalFile { url in
      let journal = try await joined(Journal(url: url))
      let store = LiveStore()
      let first = try session(journal, store)
      let peer = CareEvent(kind: .bottle(amount: nil), by: SyncSession.partnerID)
      let own = CareEvent(kind: .diaper(.mixed), by: first.caregiverID)
      #expect(try await journal.append(own) == .saved)
      // Somebody else's upload lands between reading and sending: the log takes no box with ours.
      await store.beforeUpload { try await store.add([peer]) }
      await store.failBoxes(true)
      #expect(try await first.synchronize().pendingCount == 0)
      let outage = try await first.diagnostics()
      #expect(outage.status == .synced && outage.lastErrorCode == nil && outage.lastSync != nil)
      #expect(try await first.snapshot().summaryPending)
      #expect(await store.uploads == [own.id])
      #expect(await store.boxes.isEmpty)

      let relaunch = try session(Journal(url: url), store)
      await store.failBoxes(false)
      try await relaunch.synchronize()
      #expect(try await !relaunch.snapshot().summaryPending)
      #expect(await store.widget().content?.feeds == 1)
      #expect(await store.uploads == [own.id])
    }
  }

  @Test func conflictGoesUpOnceAndCountsOnlyForItsAccountAndLog() async throws {
    try await withJournalFile { url in
      let journal = try await joined(Journal(url: url))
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
      #expect(try await journal.load().contains(own))
      // The log gets this version once.
      #expect(await store.uploads == [own.id, next.id])
      #expect(try await live.diagnostics().integrityConflictCount == 1)
      for another in [
        SyncScope(accountID: UUID(), logID: scope.logID),
        SyncScope(accountID: scope.accountID, logID: UUID()),
      ] {
        try await journal.stopSharing()
        let switched = try await session(joined(journal, scope: another), store, scope: another)
        let diagnostic = try await switched.diagnostics()
        #expect(diagnostic.integrityConflictCount == 0 && diagnostic.pendingCount == 2)
        #expect(try await journal.scopedState(another).cursor == nil)
      }
    }
  }

  @Test func catchUpStartsAfterTheLastRowItKept() async throws {
    try await withJournalFile { url in
      let journal = try await joined(Journal(url: url))
      let store = LiveStore()
      let live = try session(journal, store)
      for index in 1...501 { try await store.add(row(index)) }
      let peers = await store.newest
      try await live.prepare()
      let own = CareEvent(kind: .diaper(.mixed), by: live.caregiverID)
      try await journal.append(own)
      try await live.synchronize()
      let cursor = try #require(await store.newest)
      #expect(try await journal.scopedState(scope).cursor == cursor)
      try await store.add(row(502))
      try await live.synchronize()
      #expect(try await store.reads == [nil, peers, cursor])
      #expect(await store.uploads == [own.id])
      #expect(try await journal.load().count == 503)
    }
  }

  @Test func readBackFailureLeavesCursorBehindUnverifiedRows() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url) { path, offset in
        if offset != 0 { throw JournalError.verificationFailed }
        return try Data(contentsOf: path)
      }
      try await journal.append(CareEvent(kind: .diaper(.wet)))
      _ = try await joined(journal)
      let store = LiveStore()
      let live = try session(journal, store)
      let peer = try row(1)
      await store.add(peer)
      #expect(try await live.synchronize().catchUpFailed)
      #expect(try await journal.scopedState(scope).cursor == nil)
      let reopened = try session(Journal(url: url), store)
      #expect(try await !reopened.synchronize().catchUpFailed)
      #expect(try await journal.scopedState(scope).cursor == store.newest)
      #expect(try await journal.load().filter { $0.id == peer.cursor.id }.count == 1)
    }
  }

  @Test func invalidationDropsLatePageAndPracticeJournalNeverOpens() async throws {
    try await withJournalFile { url in
      let store = LiveStore()
      #expect(throws: SyncSessionError.realDataBlocked) {
        try session(Journal(practiceURL: url, readBack: nil), store)
      }
      #expect(!FileManager.default.fileExists(atPath: url.path))
      let journal = try await joined(Journal(url: url))
      let live = try session(journal, store)
      let remote = try row(9)
      await store.add(remote)
      await store.nextPage { await live.invalidate() }
      await #expect(throws: CancellationError.self) { try await live.synchronize() }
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
        await joined(Journal(url: erased.appendingPathComponent("events.jsonl"))), store)
      let second = try session(await joined(Journal(url: other)), store)
      let event = try row(9)
      await store.add(event)
      await store.nextPage {
        await first.invalidate()
        try LocalErase.remove(erased)
      }
      await #expect(throws: CancellationError.self) { try await first.synchronize() }
      try LocalErase.verifyAbsent([erased])
      try await second.synchronize()
      #expect(try await second.liveEvents().contains { $0.id == event.cursor.id })
      #expect(throws: JournalError.verificationFailed) {
        try LocalErase.verifyAbsent([erased, other])
      }
    }
  }
}
