#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// An account can keep its caregiver ID across logs. An answer still counts for one log only.
  struct TwoLogsTests {
    /// Creating shares what is here without a question.
    enum Start: CaseIterable {
      case create, add, archive

      var choice: JoinChoice { self == .archive ? .archive : .add }
    }

    private struct Log {
      let scope: SyncScope
      let store = RealStore()
      let partners = CareEvent(kind: .diaper(.dirty), by: UUID())
    }

    private let mine = UUID()
    private let one: Log
    private let two: Log

    init() {
      let account = UUID()
      one = Log(scope: SyncScope(accountID: account, logID: UUID()))
      two = Log(scope: SyncScope(accountID: account, logID: UUID()))
    }

    private func session(_ journal: Journal, _ log: Log) throws -> SyncSession {
      try .live(journal: journal, transport: log.store, scope: log.scope, caregiverID: mine)
    }

    private func share(
      _ journal: Journal, _ log: Log, _ start: Start = .create
    ) async throws -> SyncSession {
      if start != .create { try await log.store.add([log.partners]) }
      try await journal.finishJoin(
        logID: log.scope.logID, joinID: mine, choice: start.choice,
        summary: journal.joinSummary(log.scope), lines: log.store.rows.map(\.line),
        scope: log.scope)
      let live = try session(journal, log)
      try await live.synchronize()
      return live
    }

    private func answer(_ journal: Journal, _ log: Log) async throws -> JoinReceipt? {
      try await journal.joinAnswer(joinID: mine, scope: log.scope)
    }

    @Test(arguments: Start.allCases, Start.allCases)
    func eachLogGetsItsOwnAnswer(_ first: Start, _ second: Start) async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let before = CareEvent(kind: .bottle(amount: nil))
        try await journal.append(before)
        let live = try await share(journal, one, first)
        let shared = CareEvent(kind: .diaper(.wet), by: mine)
        try await journal.append(shared)
        try await live.synchronize()
        let sent = await one.store.uploads
        #expect(Set(sent) == (first == .archive ? [shared.id] : [before.id, shared.id]))

        let here = try await journal.load()
        #expect(try await answer(journal, two) == nil)
        await #expect(throws: JoinHistoryChanged.self, "Joined without asking") {
          try await journal.checkJoinHistory(
            logID: two.scope.logID, joinID: mine, summary: nil, scope: two.scope)
        }
        #expect(try await journal.joinSummary(two.scope).count == here.count)

        _ = try await share(journal, two, second)
        #expect(try await answer(journal, two)?.choice == second.choice)
        #expect(try await answer(journal, one) == nil)
        #expect(
          await Set(two.store.uploads) == (second == .archive ? [] : Set(here.map(\.id))))
        await #expect(throws: JournalError.restoreConflict) { try await live.synchronize() }
        #expect(await one.store.uploads == sent)
        let archives = try await journal.archivedLogIDs()
        var exported: Set<Set<UUID>> = []
        for archive in archives {
          exported.insert(Set(try await journal.archivedEvents(logID: archive).map(\.id)))
        }
        var expected: Set<Set<UUID>> = []
        if first == .archive { expected.insert([before.id]) }
        if second == .archive { expected.insert(Set(here.map(\.id))) }
        #expect(archives.count == expected.count && exported == expected)
      }
    }

    @Test(arguments: [false, true])
    func birthDetailsNeedAYesForEachLog(_ yes: Bool) async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        try await journal.changeBirthDetails(.sex(.female))
        let stamp = CareEvent.HLC(wall: 1, counter: 0)
        let birth = try #require(BirthDate(text: "2025-11-06"))
        let theirs = BirthDetails(birthDate: BirthDetail(value: birth, stamp: stamp))
        await one.store.setDetails(BirthDetailsRow(details: theirs, revision: 1))
        _ = try await share(journal, one, .add)
        #expect(try await journal.birthDetails().details.values == theirs.values)
        if yes {
          #expect(
            try await journal.includeBirthDetails(
              theirs.values, seeing: BirthDetailsRow(), joinID: mine, scope: two.scope))
          #expect(
            try await journal.hasOpenBirthDetailsAnswer(joinID: mine, scope: two.scope))
        }
        _ = try await share(journal, two, .add)
        #expect(await one.store.detailRequests.isEmpty)
        #expect(await two.store.detailRequests.count == (yes ? 1 : 0))
        #expect(
          await two.store.details.details.values == (yes ? theirs.values : BirthDetailValues()))
        #expect(try await journal.ownBirthDetails().values == theirs.values)
      }
    }

    /// The same caregiver ID removed it, but before this log was shared.
    @Test(arguments: [false, true])
    func removedInTheFirstLogStaysPrivateInTheSecond(alreadyThere: Bool) async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let live = try await share(journal, one)
        let entry = CareEvent(kind: .bottle(amount: nil), by: mine)
        let removal = CareEvent(
          kind: .correction(entryID: entry.id, replacement: nil, observed: [entry.id]), by: mine)
        try await journal.append(entry)
        try await live.synchronize()
        try await journal.append(removal)
        try await live.synchronize()
        #expect(await one.store.uploads == [entry.id, removal.id])

        if alreadyThere { try await two.store.add([entry]) }
        let next = try await share(journal, two, .add)
        if !alreadyThere { try await two.store.add([entry]) }
        for _ in 0..<2 { try await next.synchronize() }
        #expect(await two.store.uploads.isEmpty)
        #expect(try await answer(journal, two)?.removedRoots == [entry.id])
      }
    }

    @Test(arguments: [JoinChoice.add, .archive], [Start.add, .archive])
    func unfinishedAnswerEndsWithTheNextLog(_ first: JoinChoice, _ second: Start) async throws {
      try await withJournalFile { url in
        let line = try #require(
          String(data: Journal.line(for: one.partners), encoding: .utf8))
        let interrupted = Journal(url: url) { file, offset in
          let data = try Data(contentsOf: file).dropFirst(Int(offset))
          if data.range(of: Data(line.utf8)) != nil { throw JournalError.verificationFailed }
          return data
        }
        let old = CareEvent(kind: .note("Synthetic old entry"))
        try await interrupted.append(old)
        await #expect(throws: JournalError.verificationFailed) {
          try await interrupted.finishJoin(
            logID: one.scope.logID, joinID: mine, choice: first,
            summary: interrupted.joinSummary(), lines: [line], scope: one.scope)
        }
        let journal = Journal(url: url)
        #expect(try await answer(journal, one)?.completed == false)
        #expect(try await answer(journal, two) == nil)
        let new = CareEvent(kind: .diaper(.mixed))
        try await journal.append(new)
        let here = Set(try await journal.load().map(\.id))
        #expect(here.contains(old.id) == (first == .add))
        _ = try await share(journal, two, second)
        #expect(await Set(two.store.uploads) == (second == .add ? here : []))
        #expect(try await answer(journal, one) == nil)
        var exported: Set<UUID> = []
        for archive in try await journal.archivedLogIDs() {
          exported.formUnion(try await journal.archivedEvents(logID: archive).map(\.id))
        }
        #expect(exported.contains(old.id) == (first == .archive || second == .archive))
        #expect(exported.contains(new.id) == (second == .archive))
        #expect(try await journal.returnToLog(joinID: mine, scope: one.scope) == .first)
      }
    }

    @Test func comingBackEndsTheOtherLog() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        let live = try await share(journal, one)
        let entry = CareEvent(kind: .diaper(.wet), by: mine)
        try await journal.append(entry)
        try await live.synchronize()
        let next = try await share(journal, two)
        #expect(try await journal.returnToLog(joinID: mine, scope: one.scope) == .resumed)
        await #expect(throws: JournalError.restoreConflict) { try await next.synchronize() }
        try await live.synchronize()
        #expect(await one.store.uploads == [entry.id])

        let back = try await journal.returnBySignIn(joinID: mine, scope: two.scope, lines: [])
        #expect(back == .resumed)
        await #expect(throws: JournalError.restoreConflict) { try await live.synchronize() }
      }
    }
  }
#endif
