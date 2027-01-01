import Foundation
import Testing

@testable import Core

struct SharingJournalTests {
  private let legacy = Data(
    #"{"id":"AAAAAAAA-0000-4000-8000-000000000003","date":25,"kind":{"pumpStart":{}}}"#.utf8)

  @Test func historyTitleHandlesEmptySingleDayAndCrossYear() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    func title(_ dates: [Date]) -> String {
      let entries = dates.map { TimelineEntry(id: UUID(), value: .diaper(date: $0, kind: .wet)) }
      return JoinSummary(entries: entries, calendar: calendar)
        .historyTitle(calendar: calendar, locale: Locale(identifier: "en_US"))
    }
    let first = try #require(calendar.date(from: DateComponents(year: 2025, month: 12, day: 31)))
    let last = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
    #expect(title([]) == "No entries")
    #expect(title([first]) == "1 entry · Dec 31")
    #expect(title([first, last]) == "2 entries · Dec 31, 2025 to Jan 1, 2026")
  }

  @Test func summaryCountsVisibleRowsAndUsesCalendarDays() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 3_600)!
    let first = CareEvent(
      date: Date(timeIntervalSince1970: -3_500), kind: .nursingStart(side: .left))
    let last = CareEvent(date: Date(timeIntervalSince1970: 90_000), kind: .bottle(amount: nil))
    let removed = CareEvent(date: Date(timeIntervalSince1970: -100_000), kind: .diaper(.wet))
    let hide = CareEvent(kind: .correction(entryID: removed.id, replacement: nil, observed: []))
    let stop = CareEvent(kind: .nursingStop(startID: first.id))
    let timeline = Timeline(events: [last, hide, stop, removed, first])
    let summary = JoinSummary(entries: timeline.entries, calendar: calendar)
    #expect(summary.count == 2)
    #expect(summary.firstDay == Date(timeIntervalSince1970: -3_600))
    #expect(summary.lastDay == Date(timeIntervalSince1970: 82_800))
    let empty = JoinSummary(entries: [])
    #expect(empty.count == 0 && empty.firstDay == nil && empty.lastDay == nil)
  }

  @Test func failedReadBackCannotOptInAndPracticeJournalNeverShares() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let practice = Journal(
        practiceURL: directory.appendingPathComponent("practice/events.jsonl"), readBack: nil)
      await #expect(throws: SyncSessionError.realDataBlocked) {
        try await practice.prepareSharing()
      }
      await #expect(throws: SyncSessionError.realDataBlocked) { try await practice.joinSummary() }
      await #expect(throws: SyncSessionError.realDataBlocked) {
        try await practice.archivedLogIDs()
      }

      let real = Journal(url: url)
      _ = try await real.load()
      let original = legacy + Data([10])
      try original.write(to: url)
      #expect(try await real.sharingCaregiverID() == nil)
      #expect(try await real.archivedLogIDs().isEmpty)
      let interrupted = Journal(url: url, readBack: { _, _ in Data() })
      await #expect(throws: JournalError.verificationFailed) {
        try await interrupted.prepareSharing()
      }
      let marker = directory.appendingPathComponent("events.jsonl.sharing-v2")
      #expect(!FileManager.default.fileExists(atPath: marker.path))
      let id = try await real.prepareSharing()
      #expect(try await real.prepareSharing() == id)
      #expect(try await real.sharingCaregiverID() == id)
      #expect(
        try await real.load().map(\.id) == [
          UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000003")!
        ])
    }
  }

  private func pending(
    _ journal: Journal, _ scope: SyncScope, _ joinID: UUID
  ) async throws -> [UUID] {
    try await journal.scopedPending(scope, author: joinID, only: nil).entries.joined()
      .compactMap(Journal.remoteID)
  }

  @Test func addKeepsConflictsAndUnconfirmedLocalIDsAcrossRetry() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let local = CareEvent(kind: .diaper(.wet))
      let incoming = CareEvent(kind: .diaper(.mixed))
      let conflict = CareEvent(id: local.id, kind: .diaper(.dirty))
      let waiting = CareEvent(kind: .bottle(amount: nil))
      try await journal.append(local)
      try await journal.append(waiting)
      try await journal.markConfirmed([waiting.id])  // Another log's acknowledgement.
      let lines = try [incoming, conflict, incoming, conflict].map { event in
        try #require(String(data: try Journal.line(for: event), encoding: .utf8))
      }
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let logID = scope.logID
      let joinID = UUID()
      let summary = try await journal.joinSummary()
      let conflicts = try await journal.finishJoin(
        logID: logID, joinID: joinID, choice: .add, summary: summary, arrived: .init(lines: lines),
        scope: scope)
      #expect(conflicts == 1)
      let reopened = Journal(url: url)
      #expect(
        try await reopened.joinReceipt(logID: logID, joinID: joinID, scope: scope)?.conflictCount
          == 1)
      try await reopened.finishJoin(
        logID: logID, joinID: joinID, choice: .add, summary: summary, arrived: .init(lines: lines),
        scope: scope)
      #expect(try await reopened.load() == [local, waiting, incoming])
      // The log gets both versions of a conflict.
      #expect(try await pending(reopened, scope, joinID) == [local.id, waiting.id])
      #expect(try await reopened.scopedState(scope).conflicts == [local.id])
      await #expect(throws: JournalError.restoreConflict) {
        try await reopened.finishJoin(
          logID: logID, joinID: joinID, choice: .archive, summary: summary,
          arrived: .init(lines: lines),
          scope: scope)
      }
      let other = SyncScope(accountID: scope.accountID, logID: UUID())
      let next = try await reopened.finishJoin(
        logID: other.logID, joinID: UUID(), choice: .add, summary: reopened.joinSummary(),
        arrived: .init(lines: []), scope: other)
      #expect(next == 0)
    }
  }

  /// Practice sharing is gone. A sample entry that a phone still holds never goes up.
  @Test func practiceSamplesNeverGoUpAndEmptyArchiveIsOnlyACutoff() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.merge(SyncSession.practiceSeedLines())
      let summary = try await journal.joinSummary()
      try #require(summary.count > 0)
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let join = UUID()
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: .add, summary: summary, arrived: .init(lines: []),
        scope: scope)
      let store = LiveStore()
      let live = try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: join)
      #expect(try await live.synchronize().pendingIDs.isEmpty)
      #expect(await store.uploads.isEmpty)
      let first = UUID()
      try await journal.finishJoin(
        logID: scope.logID, joinID: first, choice: .archive, summary: summary,
        arrived: .init(lines: []),
        scope: scope)
      #expect(try await journal.load().isEmpty)
      let empty = UUID()
      try await journal.finishJoin(
        logID: scope.logID, joinID: empty, choice: .archive, summary: JoinSummary(entries: []),
        arrived: .init(lines: []), scope: scope)
      #expect(try await journal.archivedLogIDs() == [first])
      #expect(try await journal.archivedEvents(logID: empty).isEmpty)
    }
  }

  @Test func changedHistoryWithdrawsArchiveReceiptBeforeMove() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.prepareSharing()
      let summary = try await journal.joinSummary()
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let log = scope.logID
      let join = UUID()
      let receipt = JoinReceipt(
        logID: log, choice: .archive, summary: summary, completed: false, conflictCount: nil,
        accountID: scope.accountID, enrollmentID: join, removedRoots: [])
      let file = url.deletingLastPathComponent().appendingPathComponent(
        "join-\(join.uuidString).json")
      try JSONEncoder().encode(receipt).write(
        to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
      try await journal.append(CareEvent(kind: .diaper(.wet)))
      let reopened = Journal(url: url)
      for choice in [JoinChoice.archive, .add] {
        await #expect(throws: JoinHistoryChanged.self) {
          try await reopened.finishJoin(
            logID: log, joinID: join, choice: choice, summary: summary, arrived: .init(lines: []),
            scope: scope)
        }
        #expect(try await reopened.joinReceipt(logID: log, joinID: join, scope: scope) == nil)
        #expect(try await reopened.archivedLogIDs().isEmpty)
        #expect(try await reopened.joinSummary().count == summary.count + 1)
      }
    }
  }

  #if DEBUG
    @Test func interruptedUpgradeKeepsV1AndLeavesNoMarkerUntilRetry() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let original = legacy + Data([10])
        await #expect(throws: JournalError.verificationFailed) {
          try await journal.interruptSharingUpgrade(legacy: original)
        }
        #expect(try Data(contentsOf: url) == original)
        let reopened = Journal(url: url)
        #expect(try await reopened.sharingCaregiverID() == nil)
        let id = try await reopened.prepareSharing()
        #expect(try await reopened.sharingCaregiverID() == id)
        #expect(try Data(contentsOf: url) != original)
        #expect(try await reopened.load().map(\.kind) == [.pumpStart])
      }
    }
  #endif

  @Test func archiveSurvivesInterruptedMergeAndNeverRearchivesNewEntries() async throws {
    try await withJournalFile { url in
      let incoming = CareEvent(kind: .diaper(.dirty))
      let line = try #require(String(data: try Journal.line(for: incoming), encoding: .utf8))
      let interrupted = Journal(url: url) { file, offset in
        let data = try Data(contentsOf: file).dropFirst(Int(offset))
        if data.range(of: Data(line.utf8)) != nil { throw JournalError.verificationFailed }
        return data
      }
      let old = CareEvent(kind: .note("Synthetic old entry"))
      try await interrupted.append(old)
      let summary = try await interrupted.joinSummary()
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let logID = scope.logID
      let joinID = UUID()
      await #expect(throws: JournalError.verificationFailed) {
        try await interrupted.finishJoin(
          logID: logID, joinID: joinID, choice: .archive, summary: summary,
          arrived: .init(lines: [line]),
          scope: scope)
      }
      let reopened = Journal(url: url)
      let new = CareEvent(kind: .diaper(.mixed))
      let receipt = try #require(
        try await reopened.joinReceipt(logID: logID, joinID: joinID, scope: scope))
      #expect(receipt.choice == .archive && !receipt.completed)
      try await reopened.append(new)
      try await reopened.finishJoin(
        logID: logID, joinID: joinID, choice: .archive, summary: summary,
        arrived: .init(lines: [line]),
        scope: scope)
      #expect(try await reopened.archivedLogIDs() == [joinID])
      #expect(try await reopened.archivedEvents(logID: joinID) == [old])
      #expect(try await reopened.load() == [incoming, new])
      #expect(try await pending(reopened, scope, joinID) == [new.id])
      #expect(
        try await reopened.joinReceipt(logID: logID, joinID: joinID, scope: scope)?.completed
          == true)
      let nextJoin = UUID()
      try await reopened.finishJoin(
        logID: logID, joinID: nextJoin, choice: .archive, summary: reopened.joinSummary(),
        arrived: .init(lines: []),
        scope: scope)
      #expect(try await pending(reopened, scope, nextJoin).isEmpty)
      #expect(try await reopened.archivedEvents(logID: nextJoin) == [incoming, new])
      #expect(try await reopened.archivedEvents(logID: joinID) == [old])
    }
  }
}

extension SharingJournalTests {
  @Test func archiveExportCannotReadLinkedFiles() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(CareEvent(kind: .note("Synthetic private fixture")))
      let id = UUID()
      let archive = url.deletingLastPathComponent().appendingPathComponent(
        "archive-\(id.uuidString).jsonl")
      try FileManager.default.linkItem(at: url, to: archive)
      await #expect(throws: JournalError.invalidLocation) {
        try await journal.archivedEvents(logID: id)
      }
    }
  }
}
