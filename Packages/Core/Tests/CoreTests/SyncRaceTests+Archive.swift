#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  extension SyncRaceTests {
    @Test func archiveLeavesARunningFeedWhole() async throws {
      try await finishedFeed { phone, _, _, _, feed, stop in
        try await phone.append(event(11, .stopUndone(stopID: stop), by: mine))
        try await change(
          phone, feed, to: .nursing(start: began + 60, end: nil, side: .right), by: mine)
        try await phone.append(event(12, .diaper(.wet), by: mine))
        let running = try await phone.load().dropLast()
        let next = UUID()
        let nextScope = SyncScope(accountID: mine, logID: UUID(), practice: false)
        func archive() async throws {
          try await phone.finishJoin(
            logID: nextScope.logID, joinID: next, choice: .archive, summary: phone.joinSummary(),
            lines: [], scope: nextScope)
        }
        let file = await phone.url
        let before = try Data(contentsOf: file)
        try await archive()
        #expect(try await phone.load() == Array(running))
        #expect(try await phone.archivedEvents(logID: next).map(\.kind) == [.diaper(.wet)])

        // Interrupted after the archive was written, before the journal changed.
        try before.write(to: file)
        var receipt = try #require(
          try await phone.joinReceipt(logID: nextScope.logID, joinID: next, scope: nextScope))
        receipt.completed = false
        try await phone.record(receipt, joinID: next)
        let later = event(14, .bottle(amount: nil), by: mine)
        try await phone.append(later)
        try await archive()
        #expect(try await phone.load() == Array(running) + [later])
      }
    }

    @Test func archivedEntriesRestoreOnTheirOwn() async throws {
      try await finishedFeed { phone, _, other, _, feed, _ in
        try await phone.stopSharing()
        // Changed while sharing was off: the archive needs the feed it belongs to.
        try await change(
          phone, feed, to: .nursing(start: began, end: began + 60, side: .left), by: mine)
        try await phone.append(event(12, .diaper(.wet), by: mine))
        let lines = await store.rows.map(\.line)
        let back = try await phone.returnToLog(joinID: mine, scope: scope(mine), lines: lines)
        guard case .choose(let summary) = back else {
          Issue.record("Expected a new choice, got \(back)")
          return
        }
        try await phone.finishJoin(
          logID: log, joinID: mine, choice: .archive, summary: summary, lines: lines,
          scope: scope(mine))
        let id = try #require(try await phone.archivedLogIDs().first)
        let archived = try await phone.archivedEvents(logID: id)
        #expect(archived.count == 5)
        #expect(try await restored(archived) == Timeline(events: archived).entries)
        #expect(try await phone.load().map(\.id) == other.load().map(\.id))
      }
    }

    @Test func backupPutsAStopAfterItsStart() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let start = event(0, .nursingStart(side: .left), by: partner)
        let stop = event(5, .nursingStop(startID: start.id), by: partner)
        let lines = try [stop, start].map {
          try #require(String(data: Journal.line(for: $0), encoding: .utf8))
        }
        _ = try await journal.merge(lines)
        try await expectSame([journal])
        await #expect(throws: JournalError.restoreConflict) {
          try await journal.restore([event(9, .nursingStop(startID: UUID()), by: partner)])
        }
      }
    }
  }
#endif
