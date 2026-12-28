#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  extension SyncRaceTests {
    /// Overlaps and orders that only two phones can make. Each phone's backup restores on a new
    /// phone and on the other one.
    @Test func bothPhonesRestoreALogTheyMadeTogether() async throws {
      try await finishedFeed { phone, live, other, peer, feed, stop in
        let pump = event(20, .pumpStart, by: mine)
        try await phone.appendUnchecked(pump)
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
        try await phone.appendUnchecked(event(40, .pumpStop(startID: pump.id), by: mine))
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

    /// A partner's older version still times this pump. It isn't ours to finish.
    @Test func partnersHeldPumpStaysUnconvertedAfterARelaunch() async throws {
      try await withJournalFile { url in
        let live = try await share(Journal(url: url), as: mine)
        let pump = event(5, .pumpStart, by: partner)
        let diaper = event(6, .diaper(.wet), by: partner)
        try await store.add([pump, diaper])
        try await live.synchronize()
        #expect(try await live.diagnostics().heldCount == 1)
        let bytes = try Data(contentsOf: url)

        let journal = Journal(url: url)
        let relaunched = try SyncSession.live(
          journal: journal, transport: store, scope: scope(mine), caregiverID: mine)
        try await journal.finishOpenPumps()
        try await relaunched.synchronize()
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try await journal.load().map(\.id) == [diaper.id])
        #expect(try await relaunched.diagnostics().heldCount == 1)
        #expect(await store.uploads.isEmpty)

        let stop = event(25, .pumpStop(startID: pump.id), by: partner)
        try await store.add([stop])
        try await relaunched.synchronize()
        #expect(try await relaunched.diagnostics().heldCount == 0)
        let entries = try await Timeline(events: journal.load()).entries
        #expect(
          entries.first { $0.id == pump.id }?.value
            == .pump(end: stop.date, amount: nil, duration: 1200))
      }
    }
  }
#endif
