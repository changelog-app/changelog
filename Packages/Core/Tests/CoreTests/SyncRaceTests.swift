#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Two phones change the same entries at once. Both must end up right, and stay readable.
  struct SyncRaceTests {
    let log = UUID()
    let mine = UUID()
    let partner = UUID()
    let store = RealStore()
    let began = Date(
      timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded())

    func scope(_ enrollment: UUID) -> SyncScope {
      SyncScope(accountID: enrollment, logID: log, practice: false)
    }

    func share(
      _ journal: Journal, as enrollment: UUID, _ choice: JoinChoice = .add
    ) async throws -> SyncSession {
      try await journal.finishJoin(
        logID: log, joinID: enrollment, choice: choice, summary: journal.joinSummary(),
        lines: store.rows.map(\.line), scope: scope(enrollment))
      return try SyncSession.live(
        journal: journal, transport: store, scope: scope(enrollment), caregiverID: enrollment)
    }

    func event(_ minutes: Double, _ kind: CareEvent.Kind, by author: UUID) -> CareEvent {
      CareEvent(date: began + minutes * 60, kind: kind, by: author)
    }

    func running(_ journal: Journal) async throws -> [Timeline.Session] {
      try await Timeline(events: journal.load()).openSessions
    }

    /// Both phones, each with its own journal, and one finished feed that both have.
    func finishedFeed(
      _ body: (
        _ phone: Journal, SyncSession, _ other: Journal, SyncSession, _ feed: UUID, _ stop: UUID
      )
        async throws -> Void
    ) async throws {
      try await withJournalFile { url in
        try await withJournalFile { otherURL in
          let (phone, other) = (Journal(url: url), Journal(url: otherURL))
          let live = try await share(phone, as: mine)
          let peer = try await share(other, as: partner)
          let start = event(0, .nursingStart(side: .left), by: mine)
          let turn = event(4, .nursingSwitch(startID: start.id, side: .right), by: mine)
          let stop = event(10, .nursingStop(startID: start.id), by: mine)
          for event in [start, turn, stop] { try await phone.append(event) }
          try await live.synchronize()
          try await peer.synchronize()
          #expect(try await other.load().count == 3)
          try await body(phone, live, other, peer, start.id, stop.id)
        }
      }
    }

    func change(
      _ journal: Journal, _ entry: UUID, to value: Entry?, by author: UUID
    ) async throws {
      let seen = try await Timeline.observedIDs(for: entry, in: journal.load())
      try await journal.append(
        CareEvent(
          kind: .correction(entryID: entry, replacement: value, observed: seen), by: author))
    }

    /// What a new phone gets from this journal's backup.
    func restored(_ events: [CareEvent]) async throws -> [TimelineEntry] {
      let data = try Backup(events: events, volumeUnit: .milliliters, growthUnits: .metric)
        .encoded()
      var entries: [TimelineEntry] = []
      try await withJournalFile { url in
        let fresh = Journal(url: url)
        #expect(try await fresh.restore(Backup.decode(data).events) == events.count)
        entries = try await Timeline(events: fresh.load()).entries
      }
      return entries
    }

    func expectSame(_ journals: [Journal]) async throws {
      let first = try await Timeline(events: journals[0].load()).entries
      for journal in journals {
        let entries = try await Timeline(events: journal.load()).entries
        #expect(entries == first)
        #expect(try await restored(journal.eventsForBackup()) == entries)
      }
    }

    @Test func undoAndNewStopArriveInOneWrite() async throws {
      try await withJournalFile { url in
        // Each write is read back. No version on disk may show the feed running.
        let journal = Journal(url: url) { file, offset in
          let events = try Journal.replay(Data(contentsOf: file)).events
          #expect(Timeline(events: events).openSessions.isEmpty)
          return try Data(contentsOf: file).dropFirst(Int(offset))
        }
        let live = try await share(journal, as: mine)
        let start = event(0, .nursingStart(side: .left), by: partner)
        let stop = event(5, .nursingStop(startID: start.id), by: partner)
        try await store.add([start, stop])
        try await live.synchronize()
        let between = (1...499).map { event(Double($0) / 60, .diaper(.wet), by: partner) }
        let undo = event(6, .stopUndone(stopID: stop.id), by: partner)
        let again = event(9, .nursingStop(startID: start.id), by: partner)
        try await store.add(between + [undo, again])
        try await live.synchronize()
        let feed = try await Timeline(events: journal.load()).session(start.id)
        #expect(feed?.end == again.date)
        #expect(try await live.synchronize().aggregate == .synced)
      }
    }

    @Test func aStartWithoutItsStopWaitsUnseen() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let live = try await share(journal, as: mine)
        let start = event(0, .nursingStart(side: .left), by: partner)
        let stop = event(5, .nursingStop(startID: start.id), by: partner)
        // This phone already has other text under the stop's ID.
        try await journal.append(
          CareEvent(id: stop.id, date: began, kind: .diaper(.wet), by: mine))
        let lost = event(1, .pumpStart, by: partner)
        try await store.add([start, stop, lost])
        #expect(try await live.synchronize().aggregate == .failed)
        #expect(try await running(journal).isEmpty)
        #expect(try await live.diagnostics().heldCount == 2)

        // What was missing arrives later, after a relaunch.
        let relaunched = try SyncSession.live(
          journal: Journal(url: url), transport: store, scope: scope(mine), caregiverID: mine)
        try await store.add([event(8, .pumpStop(startID: lost.id), by: partner)])
        try await relaunched.synchronize()
        #expect(try await Timeline(events: journal.load()).session(lost.id)?.end != nil)
        #expect(try await relaunched.diagnostics().heldCount == 1)
      }
    }

    @Test func largeEntryAndRefusedEntryStayWhole() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let live = try await share(journal, as: mine)
        let feed = event(0, .nursingStart(side: .left), by: mine)
        let turns = (1...99).map {
          event(
            Double($0) / 10, .nursingSwitch(startID: feed.id, side: $0 % 2 == 0 ? .left : .right),
            by: mine)
        }
        let stop = event(11, .nursingStop(startID: feed.id), by: mine)
        for event in [feed] + turns + [stop] { try await journal.append(event) }
        try await live.synchronize()
        #expect(await store.requests.map(\.count) == [101])

        // The log has other text under one of the next feed's IDs: its start can't go alone.
        let start = event(20, .nursingStart(side: nil), by: mine)
        let end = event(25, .nursingStop(startID: start.id), by: mine)
        try await store.add([
          CareEvent(id: end.id, date: began, kind: .diaper(.wet), by: partner)
        ])
        await store.disconnect(true)
        for event in [start, end, event(30, .diaper(.wet), by: mine)] {
          try await journal.append(event)
        }
        let batch = try await journal.scopedPending(scope(mine), author: mine, only: nil)[0]
        let receipt = try await store.upload(batch.map(\.line), scope: scope(mine))
        #expect(receipt.storedLines.count == 1)
        await store.disconnect(false)
        #expect(try await live.synchronize().aggregate == .failed)
        #expect(await !store.rows.contains { $0.cursor.id == start.id })
        #expect(await store.rows.count == 103)
      }
    }

    @Test func anotherMembersUnsentEntryBlocksNothingElse() async throws {
      try await withJournalFile { url in
        // Two people used this phone. The other one is still in the log.
        let journal = Journal(url: url)
        await store.admit(partner)
        let before = event(0, .diaper(.wet), by: mine)
        let start = event(1, .nursingStart(side: .left), by: partner)
        let stop = event(5, .nursingStop(startID: start.id), by: mine)
        let after = event(6, .bottle(amount: nil), by: mine)
        for event in [before, start, stop, after] { try await journal.append(event) }
        let live = try await share(journal, as: mine)
        try await live.synchronize()
        #expect(await Set(store.rows.map(\.cursor.id)) == [before.id, after.id])
        let report = try await live.diagnostics()
        #expect(report.pendingCount == 0 && report.integrityConflictCount == 1)
        #expect(report.status == .failed)
        let later = event(7, .diaper(.wet), by: mine)
        try await journal.append(later)
        try await live.synchronize()
        #expect(await store.requests.last == [later.id])

        // Its author uploads it after all. From then on it's an ordinary entry here too.
        try await store.add(journal.load().filter { [start.id, stop.id].contains($0.id) })
        #expect(try await live.synchronize().aggregate == .synced)
        try await change(journal, start.id, to: nil, by: mine)
        try await live.synchronize()
        #expect(await store.requests.last?.count == 1)
        #expect(await store.rows.count == 6)
      }
    }

    @Test func sharingStoppedBetweenTwoRequestsSendsNothingMore() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        for minute in 0..<150 {
          try await journal.append(event(Double(minute) / 60, .diaper(.wet), by: mine))
        }
        let live = try await share(journal, as: mine)
        await store.afterUpload { try await journal.stopSharing() }
        await #expect(throws: SyncSessionError.realDataBlocked) { try await live.synchronize() }
        #expect(await store.requests.map(\.count) == [100])
      }
    }

    @Test func partnerDeletesAFeedThatRunsAgainHere() async throws {
      try await finishedFeed { phone, live, other, peer, feed, stop in
        try await phone.append(event(11, .stopUndone(stopID: stop), by: mine))
        try await change(other, feed, to: nil, by: partner)
        try await peer.synchronize()
        #expect(try await live.synchronize().aggregate == .synced)

        let now = try #require(try await running(phone).first)
        #expect(now.id != feed && now.start == began && now.side == .right && now.by == mine)
        #expect(try await Timeline(events: phone.load()).nursingSwitches(for: now.id).count == 1)
        #expect(try await live.snapshot().pendingCount == 0)
        try await peer.synchronize()
        #expect(try await Timeline(events: other.load()).entries.isEmpty)

        try await phone.append(event(20, .nursingStop(startID: now.id), by: mine))
        try await live.synchronize()
        try await peer.synchronize()
        let saved = try await Timeline(events: other.load()).entries
        #expect(
          saved.map(\.value) == [.nursing(start: began, end: began + 1200, side: .right)])
        try await expectSame([phone, other])
      }
    }

    @Test(arguments: [true, false])
    func partnerChangesAFeedThatRunsAgainHere(_ edits: Bool) async throws {
      try await finishedFeed { phone, live, other, peer, feed, stop in
        try await phone.append(event(11, .stopUndone(stopID: stop), by: mine))
        if edits {
          let shorter = Entry.nursing(start: began + 60, end: began + 300, side: .left)
          try await change(other, feed, to: shorter, by: partner)
        } else {
          try await other.append(event(12, .stopUndone(stopID: stop), by: partner))
          try await other.append(event(13, .nursingStop(startID: feed), by: partner))
        }
        try await peer.synchronize()
        try await live.synchronize()
        let now = try #require(try await running(phone).first)
        #expect(now.id == feed && now.start == began && now.side == .right)
        try await phone.append(event(20, .nursingStop(startID: feed), by: mine))
        try await live.synchronize()
        try await peer.synchronize()
        let entries = try await Timeline(events: other.load()).entries
        #expect(entries.map(\.value) == [.nursing(start: began, end: began + 1200, side: .right)])
        try await expectSame([phone, other])
      }
    }

    @Test func removedBeforeTheLogHadItNeverLeaves() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let live = try await share(journal, as: mine)
        let note = event(0, .note("Sample note"), by: mine)
        try await journal.append(note)
        try await change(journal, note.id, to: nil, by: mine)
        #expect(try await live.synchronize().pendingCount == 0)
        #expect(await store.uploads.isEmpty)
        try await change(
          journal, note.id, to: .note(date: note.date, text: "Sample note"), by: mine)
        try await live.synchronize()
        #expect(await store.uploads.count == 3)
      }
    }
  }

  extension SyncRaceTests {
    /// Overlaps and orders that only two phones can make. Each phone's backup restores on a new
    /// phone and on the other one.
    @Test func bothPhonesRestoreALogTheyMadeTogether() async throws {
      try await finishedFeed { phone, live, other, peer, feed, stop in
        let pump = event(20, .pumpStart, by: mine)
        try await phone.append(pump)
        try await phone.append(event(11, .stopUndone(stopID: stop), by: mine))
        try await other.append(event(35, .pump(amount: nil, duration: 600), by: partner))
        let theirs = event(12, .nursingStart(side: .left), by: partner)
        try await other.append(theirs)
        try await other.append(event(18, .nursingStop(startID: theirs.id), by: partner))
        let shorter = Entry.nursing(start: began, end: began + 300, side: .left)
        try await change(other, feed, to: shorter, by: partner)
        try await peer.synchronize()
        try await live.synchronize()
        try await phone.append(event(30, .nursingStop(startID: feed), by: mine))
        try await phone.append(event(40, .pumpStop(startID: pump.id), by: mine))
        for session in [live, peer] { try await session.synchronize() }
        try await expectSame([phone, other])
        #expect(try await phone.load().map(\.id) != other.load().map(\.id))
        let backups = try await [other.eventsForBackup(), phone.eventsForBackup()]
        for (journal, backup) in zip([phone, other], backups) {
          #expect(try await journal.restore(backup) == 0)
          #expect(try await journal.restore(backup + [event(50, .diaper(.wet), by: mine)]) == 1)
        }
        // Neither does one that overlaps what is here. Nothing drops out.
        let before = try await phone.load()
        let pumps = [36.0, 37].map { event($0, .pump(amount: nil, duration: 600), by: mine) }
        #expect(try await phone.restore(pumps) == 2)
        let after = try await phone.load()
        #expect(Set(after.map(\.id)) == Set((before + pumps).map(\.id)))
        #expect(after.count == before.count + 2)
        let shown = Timeline(events: after).entries.map(\.id)
        #expect(Set(shown).isSuperset(of: pumps.map(\.id)))
      }
    }

    /// A correction lists what its author had seen, and one line holds about 90 IDs. Beyond that an
    /// edit is refused, and a partner's change waits. Nothing else does.
    @Test func veryLongFeedHoldsUpNothingElse() async throws {
      try await finishedFeed { phone, live, other, peer, short, _ in
        let start = event(20, .nursingStart(side: .left), by: mine)
        let turns = (1...120).map {
          event(
            20 + Double($0) / 100,
            .nursingSwitch(startID: start.id, side: $0 % 2 == 0 ? .left : .right), by: mine)
        }
        let stop = event(25, .nursingStop(startID: start.id), by: mine)
        for event in [start] + turns + [stop] { try await phone.append(event) }
        for session in [live, peer] { try await session.synchronize() }

        let bytes = try Data(contentsOf: await other.url)
        for value in [nil, Entry.nursing(start: start.date, end: stop.date, side: .right)] {
          await #expect(throws: JournalError.lineTooLong) {
            try await change(other, start.id, to: value, by: partner)
          }
        }
        #expect(try Data(contentsOf: await other.url) == bytes)

        // Running again on both. The partner stops theirs first.
        try await phone.append(event(26, .stopUndone(stopID: stop.id), by: mine))
        for event in [
          event(27, .stopUndone(stopID: stop.id), by: partner),
          event(28, .nursingStop(startID: start.id), by: partner),
          event(29, .diaper(.wet), by: partner),
        ] { try await other.append(event) }
        try await change(other, short, to: nil, by: partner)
        let bottle = event(30, .bottle(amount: nil), by: mine)
        try await phone.append(bottle)
        for session in [peer, live, peer] {
          #expect(try await session.synchronize().aggregate == .synced)
        }
        #expect(try await running(phone).map(\.id) == [start.id])
        #expect(try await live.diagnostics().heldCount == 2)
        let shown = try await Timeline(events: phone.load()).entries
        #expect(shown.contains { $0.value == .diaper(date: began + 1740, kind: .wet) })
        #expect(!shown.contains { $0.id == short })
        #expect(try await other.load().contains { $0.id == bottle.id })

        // Once it stops here, what waited arrives and both phones agree.
        try await phone.append(event(32, .nursingStop(startID: start.id), by: mine))
        for session in [live, peer] { try await session.synchronize() }
        #expect(try await live.diagnostics().heldCount == 0)
        #expect(try await running(phone).isEmpty)
        #expect(
          try await Timeline(events: phone.load()).session(start.id)?.end == began + 28 * 60)
        try await expectSame([phone, other])
      }
    }

    @Test func bothPhonesDeleteTheSameEntry() async throws {
      try await finishedFeed { phone, live, other, peer, feed, _ in
        try await change(phone, feed, to: nil, by: mine)
        try await change(
          other, feed, to: .nursing(start: began, end: began + 300, side: .left), by: partner)
        try await change(other, feed, to: nil, by: partner)
        for session in [live, peer, live] { try await session.synchronize() }
        try await expectSame([phone, other])
      }
    }
  }
#endif
