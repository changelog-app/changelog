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
        let nextScope = SyncScope(accountID: mine, logID: UUID())
        func archive() async throws {
          try await phone.finishJoin(
            logID: nextScope.logID, joinID: next, choice: .archive, summary: phone.joinSummary(),
            arrived: .init(lines: []), scope: nextScope)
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
        try await phone.record(receipt, joinID: next, scope: nextScope)
        let later = event(14, .bottle(amount: nil), by: mine)
        try await phone.append(later)
        try await archive()
        #expect(try await phone.load() == Array(running) + [later])
      }
    }

    /// The app is killed after the archive is written, before the journal changes. Everything still
    /// shows, so it can still be edited.
    @Test func editsBeforeAnArchiveRetryMoveWithTheirEntry() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let note = event(0, .note("Sample note"), by: mine)
        let start = event(1, .nursingStart(side: .left), by: mine)
        let stop = event(5, .nursingStop(startID: start.id), by: mine)
        for event in [note, start, stop] { try await journal.append(event) }
        let before = try Data(contentsOf: url)
        _ = try await share(journal, as: mine, .archive)
        #expect(try await journal.load().isEmpty)
        try before.write(to: url)
        var receipt = try #require(
          try await journal.joinReceipt(logID: log, joinID: mine, scope: scope(mine)))
        receipt.completed = false
        try await journal.record(receipt, joinID: mine, scope: scope(mine))

        try await change(
          journal, note.id, to: .note(date: note.date, text: "Sample edit"), by: mine)
        let undo = event(6, .stopUndone(stopID: stop.id), by: mine)
        let later = event(7, .diaper(.wet), by: mine)
        for event in [undo, later] { try await journal.append(event) }
        _ = try await share(journal, as: mine, .archive)

        let archived = try await journal.archivedEvents(logID: mine)
        #expect(
          Timeline(events: archived).entries.map(\.value)
            == [.note(date: note.date, text: "Sample edit")])
        #expect(archived.count == 2)
        // Running again, so it stays, whole. So does what was logged since.
        #expect(try await journal.load() == [start, stop, undo, later])
      }
    }

    @Test func archiveKeepsThisPhonesVersionOfAConflict() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let mineOfX = event(0, .bottle(amount: nil), by: mine)
        let theirsOfX = CareEvent(
          id: mineOfX.id, date: began, kind: .diaper(.wet), by: partner)
        try await journal.append(mineOfX)
        try await store.add([theirsOfX])
        let live = try await share(journal, as: mine)
        #expect(try await live.synchronize().aggregate == .synced)
        #expect(try await live.diagnostics().integrityConflictCount == 1)
        try await journal.stopSharing()
        let diaper = event(5, .diaper(.dirty), by: mine)
        try await journal.append(diaper)

        let arrived = await store.arrived
        let back = try await journal.returnToLog(
          joinID: mine, scope: scope(mine), arrived: arrived)
        guard case .choose(let summary) = back else {
          Issue.record("Expected a new choice, got \(back)")
          return
        }
        #expect(summary.count == 2)
        try await journal.finishJoin(
          logID: log, joinID: mine, choice: .archive, summary: summary,
          arrived: arrived,
          scope: scope(mine))
        let id = try #require(try await journal.archivedLogIDs().first)
        #expect(try await journal.archivedEvents(logID: id) == [mineOfX, diaper])
        #expect(try await journal.load() == [theirsOfX])
      }
    }

    @Test func archivedEntriesRestoreOnTheirOwn() async throws {
      try await finishedFeed { phone, _, other, _, feed, _ in
        try await phone.stopSharing()
        // Changed while sharing was off: the archive needs the feed it belongs to.
        try await change(
          phone, feed, to: .nursing(start: began, end: began + 60, side: .left), by: mine)
        try await phone.append(event(12, .diaper(.wet), by: mine))
        let arrived = await store.arrived
        let back = try await phone.returnToLog(
          joinID: mine, scope: scope(mine), arrived: arrived)
        guard case .choose(let summary) = back else {
          Issue.record("Expected a new choice, got \(back)")
          return
        }
        try await phone.finishJoin(
          logID: log, joinID: mine, choice: .archive, summary: summary,
          arrived: arrived,
          scope: scope(mine))
        let id = try #require(try await phone.archivedLogIDs().first)
        let archived = try await phone.archivedEvents(logID: id)
        #expect(archived.count == 5)
        #expect(try await restored(archived) == Timeline(events: archived).entries)
        #expect(try await phone.load().map(\.id) == other.load().map(\.id))
      }
    }

    @Test func backupRestoresAStopStoredBeforeOrWithoutItsStart() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let start = event(0, .nursingStart(side: .left), by: partner)
        let stop = event(5, .nursingStop(startID: start.id), by: partner)
        let lines = try [stop, start].map {
          try #require(String(data: Journal.line(for: $0), encoding: .utf8))
        }
        _ = try await journal.merge(lines)
        try await expectSame([journal])
        // Its start is nowhere yet. The stop waits unseen, as it did where it was exported.
        let entries = try await Timeline(events: journal.load()).entries
        #expect(
          try await journal.restore([event(9, .nursingStop(startID: UUID()), by: partner)]) == 1)
        let restored = try await Timeline(events: journal.load())
        #expect(restored.entries == entries && restored.heldCount == 1)
      }
    }
  }
#endif
