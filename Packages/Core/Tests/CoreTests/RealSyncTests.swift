#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private actor RealStore: LiveSyncTransport {
    var uploads: [UUID] = []
    var rows: [SyncRow] = []
    var offline = false
    var status = MembershipStatus.owner

    func membership(logID: UUID) -> MembershipStatus { status }
    func leave(logID: UUID, joinID: UUID) { status = .none }
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) {}
    func deleteLog(logID: UUID) {}
    func putSummary(_ summary: SyncSummary, scope: SyncScope) {}
    func disconnect(_ value: Bool) { offline = value }
    func add(_ row: SyncRow) { rows.append(row) }

    func upload(_ lines: [String], scope: SyncScope) -> SyncUploadReceipt {
      uploads += lines.compactMap(Journal.remoteID)
      return SyncUploadReceipt(scope: scope, storedLines: lines, serverTime: nil)
    }

    func page(scope: SyncScope, since: Date?, after: SyncCursor?, limit: Int) throws -> SyncPage {
      guard !offline else { throw SyncFailure.offline }
      return SyncPage(scope: scope, rows: rows)
    }
  }

  struct RealSyncTests {
    private let scope = SyncScope(accountID: UUID(), logID: UUID(), practice: false)
    private let join = UUID()
    private let store = RealStore()

    private func session(_ journal: Journal, as enrollment: UUID? = nil) throws -> SyncSession {
      try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: enrollment ?? join)
    }

    private func complete(_ journal: Journal, lines: [String] = []) async throws {
      let summary = try await journal.joinSummary()
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: .add, summary: summary, lines: lines,
        scope: scope)
    }

    @Test func receiptRequiresExactAccountLogEnrollmentAndCompletedMerge() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let practice = Journal(practiceURL: url, readBack: nil)
          #expect(throws: SyncSessionError.realDataBlocked) { try session(practice) }
          #expect(throws: SyncSessionError.realDataBlocked) {
            try SyncSession.live(
              journal: real, transport: store,
              scope: SyncScope(accountID: scope.accountID, logID: scope.logID), caregiverID: join)
          }
          let live = try session(real)
          await #expect(throws: SyncSessionError.realDataBlocked) { try await live.synchronize() }
          let local = CareEvent(kind: .diaper(.wet))
          try await real.append(local)
          let file = url.deletingLastPathComponent().appendingPathComponent(
            "live-real-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
          try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
          await #expect(throws: JournalError.invalidLocation) { try await complete(real) }
          await #expect(throws: SyncSessionError.realDataBlocked) { try await live.synchronize() }
          try await real.append(CareEvent(kind: .correction(entryID: local.id, replacement: nil)))
          try FileManager.default.removeItem(at: file)
          try await complete(real)
          for wrong in [
            SyncScope(accountID: UUID(), logID: scope.logID, practice: false),
            SyncScope(accountID: scope.accountID, logID: UUID(), practice: false),
          ] {
            let other = try SyncSession.live(
              journal: real, transport: store, scope: wrong, caregiverID: join)
            await #expect(throws: JournalError.restoreConflict) { try await other.synchronize() }
          }
          await #expect(throws: SyncSessionError.realDataBlocked) {
            try await session(real, as: UUID()).synchronize()
          }
          try await live.synchronize()
          #expect(await store.uploads.isEmpty)
        }
      }
    }

    @Test func mixedJournalKeepsPracticeEditsAndUnknownRecordsLocal() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let seeds = try SyncSession.practiceSeedLines()
          let opaque = """
            {"v":2,"id":"aaaaaaaa-0000-4000-8000-000000000006","type":"futureKind",\
            "at":978307229000,"hlc":[978307229000,0],"by":null}
            """
          #expect(try await real.merge(seeds + [opaque]).unknownKept == 1)
          let seed = try #require(Journal.remoteID(seeds[1]))
          let edit = Entry.diaper(date: Date(timeIntervalSince1970: 100), kind: .mixed)
          try await real.append(CareEvent(kind: .correction(entryID: seed, replacement: edit)))
          let local = CareEvent(kind: .diaper(.wet))
          try await real.append(local)
          try await complete(real)
          try await session(real).synchronize()
          #expect(await store.uploads == [local.id])
          #expect(try Data(contentsOf: url).range(of: Data(opaque.utf8)) != nil)
        }
      }
    }

    @Test func catchesUpBeforeSendingOnlyUnconfirmedOwnAndNullAuthors() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let own = CareEvent(kind: .diaper(.wet), by: join)
          let local = CareEvent(kind: .bottle(amount: nil))
          let old = CareEvent(kind: .diaper(.mixed), by: UUID())
          let caught = CareEvent(kind: .diaper(.dirty))
          for event in [own, local, old, caught] { try await real.append(event) }
          try await real.append(
            CareEvent(
              kind: .correction(
                entryID: old.id, replacement: .diaper(date: old.date, kind: .wet)), by: join))
          let line = try #require(
            try String(data: Journal.line(for: CareEvent(kind: .pumpStart)), encoding: .utf8))
          try await complete(real, lines: [line])
          let seeded = try await real.scopedState(scope)
          let remote = try #require(Journal.remoteID(line))
          #expect(seeded.confirmed == [remote])
          let bytes = try Data(contentsOf: url).split(separator: 10)
          await store.add(
            SyncRow(
              cursor: SyncCursor(createdAt: .now, id: caught.id),
              line: try #require(String(data: bytes[3], encoding: .utf8))))
          let live = try session(real)
          await store.disconnect(true)
          #expect(try await live.synchronize().aggregate == .failed)
          #expect(await store.uploads.isEmpty)
          await store.disconnect(false)
          #expect(try await live.synchronize().aggregate == .synced)
          let report = try await live.diagnostics()
          #expect(report.localOnlyCount == 1)
          let status = SharingStatus(phase: .active, roster: nil, diagnostics: report)
          #expect(status.details.contains("1 entry only on this iPhone"))
          try await live.synchronize()
          await store.leave(logID: scope.logID, joinID: join)
          try await real.append(CareEvent(kind: .diaper(.mixed)))
          #expect(try await live.synchronize().sharingEnded)
          #expect(await store.uploads == [own.id, local.id])
          #expect(try await real.scopedState(scope).confirmed.isEmpty)
        }
      }
    }

    @Test func earlierEnrollmentStartAndLaterStopStayLocal() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let start = CareEvent(
            date: .now.addingTimeInterval(-120), kind: .nursingStart(side: .left), by: UUID())
          let stop = CareEvent(
            date: start.date.addingTimeInterval(60), kind: .nursingStop(startID: start.id),
            by: join)
          try await real.append(start)
          try await complete(real)
          try await real.append(stop)
          let live = try session(real)
          try await live.synchronize()
          #expect(await store.uploads.isEmpty)
          #expect(try await real.load().map(\.id) == [start.id, stop.id])
          #expect(try await live.diagnostics().localOnlyCount == 1)
        }
      }
    }

    @Test func preJoinRemovedTimerNeverUploadsStopUndoOrRestore() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let start = CareEvent(
            date: .now.addingTimeInterval(-120), kind: .nursingStart(side: .left))
          let remove = CareEvent(
            kind: .correction(entryID: start.id, replacement: nil, observed: [start.id]))
          try await real.append(start)
          try await real.append(remove)
          try await complete(real)
          try await real.clearSyncState(scope)
          let reopened = Journal(url: url)
          let live = try session(reopened)
          let end = start.date.addingTimeInterval(60)
          let stop = CareEvent(date: end, kind: .nursingStop(startID: start.id), by: join)
          let undo = CareEvent(kind: .stopUndone(stopID: stop.id), by: join)
          let restore = CareEvent(
            kind: .correction(
              entryID: start.id, replacement: .nursing(start: start.date, end: nil, side: .left),
              observed: [remove.id]), by: join)
          for event in [restore, stop, undo] {
            #expect(try await reopened.append(event) == .saved)
            try await live.synchronize()
            #expect(await store.uploads.isEmpty)
          }
          let expected = [start, remove, restore, stop, undo].map(\.id)
          #expect(Set(try await reopened.load().map(\.id)) == Set(expected))
        }
      }
    }

    @Test func preJoinRemovalExcludesOriginalEditsAndUndoEvenAfterCheckpointLoss() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let real = Journal(url: url)
          let note = CareEvent(kind: .note("sample"))
          let edited = Entry.note(date: note.date, text: "changed")
          try await real.append(note)
          let edit = CareEvent(kind: .correction(entryID: note.id, replacement: edited))
          try await real.append(edit, expecting: .note(date: note.date, text: "sample"))
          let remove = CareEvent(
            kind: .correction(entryID: note.id, replacement: nil, observed: [note.id, edit.id]))
          try await real.append(remove, expecting: edited)
          try await complete(real)
          try await real.clearSyncState(scope)
          let reopened = Journal(url: url)
          let undo = CareEvent(
            kind: .correction(entryID: note.id, replacement: edited, observed: [remove.id]))
          try await reopened.append(undo)
          let visible = CareEvent(kind: .diaper(.wet))
          try await reopened.append(visible)
          let live = try session(reopened)
          try await live.synchronize()
          let hide = CareEvent(kind: .correction(entryID: visible.id, replacement: nil))
          try await reopened.append(hide, expecting: .diaper(date: visible.date, kind: .wet))
          try await live.synchronize()
          #expect(await store.uploads == [visible.id, hide.id])
          #expect(try await reopened.load().count == 6)
        }
      }
    }
  }
#endif
