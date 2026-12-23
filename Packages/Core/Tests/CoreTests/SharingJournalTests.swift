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
    #expect(title([]) == "No practice entries")
    #expect(title([first]) == "1 practice entry · Dec 31")
    #expect(title([first, last]) == "2 practice entries · Dec 31, 2025 to Jan 1, 2026")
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

  @Test func failedReadBackCannotOptInAndPracticeCannotMarkRealHistoryUpgraded() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let real = Journal(url: url)
      _ = try await real.load()
      let original = legacy + Data([10])
      try original.write(to: url)
      let practice = try SharingJournal.select(directory: directory, realJournal: real)
      #expect(try SharingJournal.select(directory: directory, realJournal: real) === practice)
      #expect(try await practice.sharingCaregiverID() == nil)
      #expect(try await practice.archivedLogIDs().isEmpty)
      let practiceDirectory = await practice.url.deletingLastPathComponent()
      #expect(!FileManager.default.fileExists(atPath: practiceDirectory.path))
      let practiceID = try await practice.prepareSharing()
      #expect(try await practice.prepareSharing() == practiceID)
      #expect(try await practice.sharingCaregiverID() == practiceID)
      #expect(try await practice.joinSummary().count == 2)
      #expect(try Data(contentsOf: url) == original)
      await #expect(throws: SyncSessionError.realDataBlocked) { try await real.prepareSharing() }

      // Simulate the later real opt-in without enabling real transport.
      let interrupted = Journal(url: url, readBack: { _, _ in Data() })
      await #expect(throws: JournalError.verificationFailed) {
        try await interrupted.verifiedSharingIdentity()
      }
      let marker = directory.appendingPathComponent("events.jsonl.sharing-v2")
      #expect(!FileManager.default.fileExists(atPath: marker.path))
      let realID = try await real.verifiedSharingIdentity()
      #expect(realID != practiceID)
      #expect(try await real.verifiedSharingIdentity() == realID)
      #expect(
        try await real.load().map(\.id) == [
          UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000003")!
        ])
    }
  }

  @Test func addKeepsConflictsAndUnconfirmedLocalIDsAcrossRetry() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      let local = CareEvent(kind: .diaper(.wet))
      let incoming = CareEvent(kind: .diaper(.mixed))
      let conflict = CareEvent(id: local.id, kind: .diaper(.dirty))
      try await journal.append(local)
      try await journal.markConfirmed([local.id])  // Another log's acknowledgement.
      let lines = try [incoming, conflict, incoming, conflict].map { event in
        try #require(String(data: try Journal.line(for: event), encoding: .utf8))
      }
      let logID = UUID()
      let joinID = UUID()
      let summary = try await journal.joinSummary()
      let conflicts = try await journal.finishJoin(
        logID: logID, joinID: joinID, choice: .add, summary: summary, lines: lines)
      #expect(conflicts == 1)
      let reopened = Journal(practiceURL: url, readBack: nil)
      #expect(try await reopened.joinReceipt(logID: logID, joinID: joinID)?.conflictCount == 1)
      try await reopened.finishJoin(
        logID: logID, joinID: joinID, choice: .add, summary: summary, lines: lines)
      #expect(try await reopened.load() == [local, incoming])
      #expect(try await reopened.pendingIDs() == [local.id])
      #expect(try await reopened.integrityConflictCount() == 1)
      await #expect(throws: JournalError.restoreConflict) {
        try await reopened.finishJoin(
          logID: logID, joinID: joinID, choice: .archive, summary: summary, lines: lines)
      }
      let next = try await reopened.finishJoin(
        logID: UUID(), joinID: UUID(), choice: .add, summary: reopened.joinSummary(), lines: [])
      #expect(next == 0)
    }
  }

  @Test func addKeepsPracticeSamplesLocalAndEmptyArchiveIsOnlyACutoff() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      try await journal.prepareSharing()
      let summary = try await journal.joinSummary()
      let scope = SyncScope(accountID: UUID(), logID: UUID())
      let join = UUID()
      let samples = try SyncSession.practiceSeedLines()
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: .add, summary: summary, lines: samples)
      #expect(try await journal.joinSummary() == summary)
      #expect(try await journal.scopedPending(scope, author: join, only: nil).isEmpty)
      let first = UUID()
      try await journal.finishJoin(
        logID: scope.logID, joinID: first, choice: .archive, summary: summary, lines: [])
      #expect(try await journal.load().isEmpty)
      let empty = UUID()
      try await journal.finishJoin(
        logID: scope.logID, joinID: empty, choice: .archive, summary: JoinSummary(entries: []),
        lines: [])
      #expect(try await journal.archivedLogIDs() == [first])
      #expect(try await journal.archivedEvents(logID: empty).isEmpty)
    }
  }

  @Test func changedHistoryWithdrawsArchiveReceiptBeforeMove() async throws {
    try await withJournalFile { url in
      let journal = Journal(practiceURL: url, readBack: nil)
      try await journal.prepareSharing()
      let summary = try await journal.joinSummary()
      let log = UUID()
      let join = UUID()
      let receipt = JoinReceipt(
        logID: log, choice: .archive, summary: summary, completed: false, conflictCount: nil,
        accountID: nil, enrollmentID: nil, removedRoots: nil)
      let file = url.deletingLastPathComponent().appendingPathComponent(
        "join-\(join.uuidString).json")
      try JSONEncoder().encode(receipt).write(
        to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
      try await journal.append(CareEvent(kind: .diaper(.wet)))
      let reopened = Journal(practiceURL: url, readBack: nil)
      for choice in [JoinChoice.archive, .add] {
        await #expect(throws: JoinHistoryChanged.self) {
          try await reopened.finishJoin(
            logID: log, joinID: join, choice: choice, summary: summary, lines: [])
        }
        #expect(try await reopened.joinReceipt(logID: log, joinID: join) == nil)
        #expect(try await reopened.archivedLogIDs().isEmpty)
        #expect(try await reopened.joinSummary().count == summary.count + 1)
      }
    }
  }

  #if DEBUG
    @Test func interruptedPracticeUpgradeKeepsV1AndLeavesNoMarkerUntilRetry() async throws {
      try await withJournalFile { url in
        let journal = Journal(practiceURL: url, readBack: nil)
        let original = legacy + Data([10])
        await #expect(throws: JournalError.verificationFailed) {
          try await journal.interruptPracticeUpgrade(legacy: original)
        }
        #expect(try Data(contentsOf: url) == original)
        let reopened = Journal(practiceURL: url, readBack: nil)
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
      let interrupted = Journal(practiceURL: url) { file, offset in
        let data = try Data(contentsOf: file).dropFirst(Int(offset))
        if data.range(of: Data(line.utf8)) != nil { throw JournalError.verificationFailed }
        return data
      }
      let old = CareEvent(kind: .note("Synthetic old entry"))
      try await interrupted.append(old)
      let summary = try await interrupted.joinSummary()
      let logID = UUID()
      let joinID = UUID()
      await #expect(throws: JournalError.verificationFailed) {
        try await interrupted.finishJoin(
          logID: logID, joinID: joinID, choice: .archive, summary: summary, lines: [line])
      }
      let reopened = Journal(practiceURL: url, readBack: nil)
      let new = CareEvent(kind: .diaper(.mixed))
      let receipt = try #require(try await reopened.joinReceipt(logID: logID, joinID: joinID))
      #expect(receipt.choice == .archive && !receipt.completed)
      try await reopened.append(new)
      try await reopened.finishJoin(
        logID: logID, joinID: joinID, choice: .archive, summary: summary, lines: [line])
      #expect(try await reopened.archivedLogIDs() == [joinID])
      #expect(try await reopened.archivedEvents(logID: joinID) == [old])
      #expect(try await reopened.load() == [incoming, new])
      #expect(try await reopened.pendingIDs() == [new.id])
      #expect(try await reopened.joinReceipt(logID: logID, joinID: joinID)?.completed == true)
      let nextJoin = UUID()
      try await reopened.finishJoin(
        logID: logID, joinID: nextJoin, choice: .archive, summary: reopened.joinSummary(), lines: []
      )
      #expect(try await reopened.pendingIDs().isEmpty)
      #expect(try await reopened.archivedEvents(logID: nextJoin) == [incoming, new])
      #expect(try await reopened.archivedEvents(logID: joinID) == [old])
    }
  }

  @Test func practiceArchiveExportCannotReadLinkedFiles() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let real = Journal(url: url)
      try await real.append(CareEvent(kind: .note("Synthetic private fixture")))
      let practice = try SharingJournal.select(directory: directory, realJournal: real)
      try await practice.prepareSharing()
      let practiceDirectory = await practice.url.deletingLastPathComponent()
      let id = UUID()
      let archive = practiceDirectory.appendingPathComponent("archive-\(id.uuidString).jsonl")
      try FileManager.default.linkItem(at: url, to: archive)
      await #expect(throws: JournalError.invalidLocation) {
        try await practice.archivedEvents(logID: id)
      }
    }
  }
}
