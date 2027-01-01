#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// One log ended, and the same two people start another.
  struct ShareAgainTests {
    private struct Person {
      let journal: Journal
      let name: String
      let account = UUID()
      /// The same in every log, until someone is removed.
      var caregiver = UUID()

      func scope(_ log: UUID) -> SyncScope { SyncScope(accountID: account, logID: log) }

      func join(_ log: UUID, _ store: RealStore) async throws -> SyncSession {
        try await journal.finishJoin(
          logID: log, joinID: caregiver, choice: .add, summary: journal.joinSummary(scope(log)),
          arrived: store.arrived, scope: scope(log))
        return try .live(
          journal: journal, transport: store, scope: scope(log), caregiverID: caregiver)
      }
    }

    private func withPeople(_ body: (Person, Person) async throws -> Void) async throws {
      try await withJournalFile { one in
        try await withJournalFile { two in
          try await body(
            Person(journal: Journal(url: one), name: "Robin"),
            Person(journal: Journal(url: two), name: "Sage"))
        }
      }
    }

    private func name(_ event: CareEvent, for reader: Person, other: Person) -> String? {
      Attribution.name(
        for: event.by, caregiverID: reader.caregiver,
        names: [reader.caregiver: reader.name, other.caregiver: other.name])
    }

    private func events(_ person: Person) async throws -> [UUID: CareEvent] {
      let events = try await person.journal.load()
      #expect(Set(events.map(\.id)).count == events.count)
      return Dictionary(events.map { ($0.id, $0) }) { first, _ in first }
    }

    @Test(arguments: [false, true])
    func bothHaveAllOnceAndKnowWhoLoggedIt(invitedAgain: Bool) async throws {
      try await withPeople { robin, sage in
        var sage = sage
        let old = CareEvent(kind: .bottle(amount: nil))
        let both = CareEvent(kind: .note("Sample note"))
        try await robin.journal.append(both)
        // From a backup: the same line on both phones.
        let (from, other) = (await robin.journal.url, await sage.journal.url)
        try FileManager.default.createDirectory(
          at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: from, to: other)
        try await robin.journal.append(old)
        let first = (log: UUID(), store: RealStore())
        let lives = [
          try await robin.join(first.log, first.store), try await sage.join(first.log, first.store),
        ]
        let robins = CareEvent(kind: .diaper(.wet), by: robin.caregiver)
        let sages = CareEvent(kind: .diaper(.dirty), by: sage.caregiver)
        try await robin.journal.append(robins)
        try await sage.journal.append(sages)
        for live in lives + lives { try await live.synchronize() }
        let unsent = CareEvent(kind: .diaper(.mixed), by: sage.caregiver)
        try await sage.journal.append(unsent)
        for person in [robin, sage] {
          try await person.journal.clearSyncState(person.scope(first.log))
        }

        if invitedAgain { sage.caregiver = UUID() }
        let next = (log: UUID(), store: RealStore())
        let robinsLive = try await robin.join(next.log, next.store)
        try await robinsLive.synchronize()
        let sagesLive = try await sage.join(next.log, next.store)
        for live in [sagesLive, robinsLive, sagesLive] { try await live.synchronize() }

        let all = Set([old, both, robins, sages, unsent].map(\.id))
        let (here, there) = (try await events(robin), try await events(sage))
        #expect(Set(here.keys) == all && Set(there.keys) == all)
        let sent = await next.store.rows.map(\.cursor.id)
        #expect(sent.count == all.count && Set(sent) == all)
        for event in [old, both] {
          #expect(name(try #require(here[event.id]), for: robin, other: sage) == nil)
          #expect(name(try #require(there[event.id]), for: sage, other: robin) == nil)
        }
        #expect(name(try #require(here[robins.id]), for: robin, other: sage) == "you")
        #expect(name(try #require(there[robins.id]), for: sage, other: robin) == "Robin")
        for event in [sages, unsent] {
          // Who was removed is someone new: nobody guesses whose the old entries are.
          #expect(
            name(try #require(here[event.id]), for: robin, other: sage)
              == (invitedAgain ? nil : "Sage"))
          #expect(
            name(try #require(there[event.id]), for: sage, other: robin)
              == (invitedAgain ? nil : "you"))
        }
      }
    }

    /// Removed before anything was shared. Undoing that in the second log doesn't share it either.
    @Test func removalFromBeforeSharingAndItsUndoStayPrivate() async throws {
      try await withPeople { robin, _ in
        let entry = CareEvent(kind: .diaper(.dirty))
        let removal = CareEvent(
          kind: .correction(entryID: entry.id, replacement: nil, observed: [entry.id]))
        for event in [entry, removal] { try await robin.journal.append(event) }
        let first = (log: UUID(), store: RealStore())
        try await robin.join(first.log, first.store).synchronize()
        try await robin.journal.clearSyncState(robin.scope(first.log))

        let next = (log: UUID(), store: RealStore())
        let live = try await robin.join(next.log, next.store)
        try await live.synchronize()
        try await robin.journal.append(
          CareEvent(
            kind: .correction(
              entryID: entry.id, replacement: .diaper(date: entry.date, kind: .dirty),
              observed: [entry.id, removal.id]), by: robin.caregiver))
        let other = CareEvent(kind: .diaper(.wet), by: robin.caregiver)
        try await robin.journal.append(other)
        try await live.synchronize()
        #expect(await first.store.uploads.isEmpty)
        #expect(await next.store.uploads == [other.id])
      }
    }
  }
#endif
