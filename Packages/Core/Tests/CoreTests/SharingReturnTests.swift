import Foundation
import Testing

@testable import Core

/// An answer covers one unbroken stretch of sharing. Coming back asks again only about new entries.
struct SharingReturnTests {
  private let account = UUID()
  private let log = UUID()
  private let mine = UUID()
  private let store = RealStore()
  private var scope: SyncScope { SyncScope(accountID: account, logID: log) }

  private func share(_ journal: Journal, _ choice: JoinChoice = .add) async throws -> SyncSession {
    let arrived = await store.arrived
    try await journal.finishJoin(
      logID: log, joinID: mine, choice: choice, summary: journal.joinSummary(scope),
      arrived: arrived,
      scope: scope)
    return try session(journal)
  }

  private func session(_ journal: Journal) throws -> SyncSession {
    try SyncSession.live(journal: journal, transport: store, scope: scope, caregiverID: mine)
  }

  /// A shared diaper, one entry removed before sharing, then sign-out.
  private func sharedThenSignedOut(_ journal: Journal) async throws -> CareEvent {
    let removed = CareEvent(kind: .diaper(.dirty))
    let removal = CareEvent(kind: .correction(entryID: removed.id, replacement: nil))
    for event in [removed, removal] { try await journal.append(event) }
    let live = try await share(journal)
    let diaper = CareEvent(kind: .diaper(.wet), by: mine)
    try await journal.append(diaper)
    try await live.synchronize()
    #expect(await store.uploads == [diaper.id])
    try await journal.stopSharing()
    return diaper
  }

  private func comeBack(_ journal: Journal) async throws -> JoinSummary {
    #expect(try await journal.returnToLog(joinID: mine, scope: scope) == .compare)
    let before = await store.uploads
    await #expect(throws: SyncSessionError.realDataBlocked) {
      try await session(journal).synchronize()
    }
    #expect(await store.uploads == before)
    let arrived = await store.arrived
    let back = try await journal.returnToLog(
      joinID: mine, scope: scope, arrived: arrived)
    guard case .choose(let summary) = back else {
      Issue.record("Expected a new choice, got \(back)")
      return JoinSummary(entries: [])
    }
    return summary
  }

  @Test(arguments: [JoinChoice.add, .archive])
  func anotherAccountsLogNeedsANewAnswerForExactlyItsEntries(_ choice: JoinChoice) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      let own = CareEvent(kind: .bottle(amount: nil))
      try await journal.append(own)
      // Someone else signs in on this phone and shares another log.
      let guest = UUID()
      let other = SyncScope(accountID: UUID(), logID: UUID())
      let theirs = CareEvent(kind: .note("Sample note"), by: UUID())
      let line = try #require(String(data: Journal.line(for: theirs), encoding: .utf8))
      try await journal.finishJoin(
        logID: other.logID, joinID: guest, choice: .add, summary: journal.joinSummary(),
        arrived: .init(lines: [line]), scope: other)
      try await journal.stopSharing()

      let summary = try await comeBack(journal)
      #expect(summary.count == 2)
      let live = try await share(journal, choice)
      #expect(try await live.synchronize().aggregate == .synced)
      let added = await store.uploads.filter { $0 != shared.id }
      #expect(Set(added) == (choice == .add ? [own.id, theirs.id] : []))
      if choice == .archive {
        let archive = try #require(try await journal.archivedLogIDs().first)
        #expect(
          try await Set(journal.archivedEvents(logID: archive).map(\.id))
            .isSuperset(of: [own.id, theirs.id]))
        #expect(
          try await !journal.archivedEvents(logID: archive).contains { $0.id == shared.id })
        #expect(try await journal.load().map(\.id) == [shared.id])
      }
    }
  }

  @Test func removedEntriesStayWhateverTheNextAnswerIs() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      let backup = try await journal.eventsForBackup()
      let entry = try #require(backup.first { $0.kind == .diaper(.dirty) })
      let removal = try #require(
        backup.first { $0.kind == .correction(entryID: entry.id, replacement: nil) })
      try await journal.append(CareEvent(kind: .bottle(amount: nil)))
      _ = try await comeBack(journal)
      let live = try await share(journal, .archive)

      // An old backup brings the removed entry back, and even undoing its removal keeps it here.
      #expect(try await journal.restore(backup) > 0)
      try await journal.append(
        CareEvent(
          kind: .correction(
            entryID: entry.id, replacement: .diaper(date: entry.date, kind: .dirty),
            observed: [entry.id, removal.id]), by: mine))
      try await live.synchronize()
      #expect(await store.uploads == [shared.id])
    }
  }

  @Test func nothingNewResumesWithoutAsking() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await sharedThenSignedOut(journal)
      #expect(try await journal.returnToLog(joinID: mine, scope: scope) == .resumed)
      // Logged while sharing but not sent yet: the first answer covers it.
      let unsent = CareEvent(kind: .diaper(.mixed), by: mine)
      try await journal.append(unsent)
      try await journal.stopSharing()
      let rejoined = UUID()
      #expect(try await journal.returnToLog(joinID: rejoined, scope: scope) == .resumed)
      let live = try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: rejoined)
      try await live.synchronize()
      #expect(await store.uploads.last == unsent.id)
      // A relaunch keeps the receipt. Only a stop removes it.
      let relaunched = Journal(url: url)
      try await relaunched.stopSharing(except: account)
      let receipt = try await relaunched.joinReceipt(logID: log, joinID: rejoined, scope: scope)
      #expect(receipt?.completed == true)
    }
  }

  @Test func removedWhileSharingWasOffStaysEvenAfterUndo() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      let entry = CareEvent(kind: .diaper(.mixed))
      let removal = CareEvent(kind: .correction(entryID: entry.id, replacement: nil))
      for event in [entry, removal] { try await journal.append(event) }
      let arrived = await store.arrived
      let back = try await journal.returnToLog(
        joinID: mine, scope: scope, arrived: arrived)
      #expect(back == .resumed)
      try await journal.append(
        CareEvent(
          kind: .correction(
            entryID: entry.id, replacement: .diaper(date: entry.date, kind: .mixed),
            observed: [entry.id, removal.id]), by: mine))
      try await session(journal).synchronize()
      #expect(await store.uploads == [shared.id])
    }
  }

  @Test(arguments: [JoinChoice.add, .archive])
  func aRunningTimerIsLoggedOnceItStops(_ choice: JoinChoice) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      let start = CareEvent(
        date: .now.addingTimeInterval(-60), kind: .nursingStart(side: .left), by: mine)
      try await journal.append(start)
      let arrived = await store.arrived
      #expect(
        try await journal.returnToLog(joinID: mine, scope: scope, arrived: arrived)
          == .resumed)
      try await journal.stopSharing()
      let old = CareEvent(kind: .bottle(amount: nil), by: mine)
      try await journal.append(old)
      #expect(try await comeBack(journal).count == 1)
      let live = try await share(journal, choice)
      let stop = CareEvent(kind: .nursingStop(startID: start.id), by: mine)
      try await journal.append(stop)
      try await live.synchronize()
      let sent = Set([shared.id, start.id, stop.id] + (choice == .add ? [old.id] : []))
      #expect(await Set(store.uploads) == sent)
    }
  }

  @Test func resumingReadsTheWholeLogAgain() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      // Someone else shares an empty log on this phone and archives everything here.
      let other = SyncScope(accountID: UUID(), logID: UUID())
      try await journal.finishJoin(
        logID: other.logID, joinID: UUID(), choice: .archive, summary: journal.joinSummary(),
        arrived: .init(lines: []), scope: other)
      #expect(try await journal.load().isEmpty)
      #expect(try await journal.returnToLog(joinID: mine, scope: scope) == .resumed)
      try await session(journal).synchronize()
      #expect(try await journal.load().map(\.id) == [shared.id])
      #expect(await store.uploads == [shared.id])
    }
  }

  @Test func changesToSharedEntriesAskToo() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = try await sharedThenSignedOut(journal)
      let edit = CareEvent(
        kind: .correction(
          entryID: shared.id, replacement: .diaper(date: shared.date, kind: .mixed),
          observed: [shared.id]))
      try await journal.append(edit)
      #expect(try await comeBack(journal).count == 1)
      try await share(journal).synchronize()
      #expect(await store.uploads == [shared.id, edit.id])

      try await journal.stopSharing()
      let removal = CareEvent(
        kind: .correction(entryID: shared.id, replacement: nil, observed: [edit.id]))
      try await journal.append(removal)
      #expect(try await comeBack(journal).count == 1)
      // What was removed before sharing still never leaves.
      try await share(journal).synchronize()
      #expect(await store.uploads == [shared.id, edit.id, removal.id])
    }
  }

  @Test func newerEntriesChangeTheQuestion() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await sharedThenSignedOut(journal)
      try await journal.append(CareEvent(kind: .bottle(amount: nil)))
      let asked = try await comeBack(journal)
      try await journal.append(CareEvent(kind: .bottle(amount: nil)))
      await #expect(throws: JoinHistoryChanged.self) {
        try await journal.finishJoin(
          logID: log, joinID: mine, choice: .add, summary: asked, arrived: .init(lines: []),
          scope: scope)
      }
      #expect(try await comeBack(journal).count == 2)
      // An interrupted answer doesn't survive the next sign-out.
      try await journal.stopSharing()
      #expect(try await journal.joinReceipt(logID: log, joinID: mine, scope: scope) == nil)
    }
  }
}

/// Signing in brings a log back without a code, also on a phone that never shared it.
struct SignInReturnTests {
  private let mine = UUID()
  private let store = RealStore()
  private let scope = SyncScope(accountID: UUID(), logID: UUID())
  private let shared = CareEvent(kind: .diaper(.wet), by: UUID())

  private func line(_ event: CareEvent) throws -> String {
    try #require(String(data: Journal.line(for: event), encoding: .utf8))
  }

  private func comeBack(_ journal: Journal) async throws -> JoinSummary {
    let back = try await journal.returnBySignIn(
      joinID: mine, scope: scope, arrived: .init(lines: [line(shared)]))
    guard case .choose(let summary) = back else {
      Issue.record("Expected a comparison, got \(back)")
      return JoinSummary(entries: [])
    }
    return summary
  }

  private func finish(
    _ journal: Journal, _ choice: JoinChoice, _ summary: JoinSummary
  ) async throws -> [UUID] {
    try await journal.finishJoin(
      logID: scope.logID, joinID: mine, choice: choice, summary: summary,
      arrived: .init(lines: [line(shared)]),
      scope: scope)
    let live = try SyncSession.live(
      journal: journal, transport: store, scope: scope, caregiverID: mine)
    try await live.synchronize()
    return await store.uploads.filter { $0 != shared.id }
  }

  @Test func emptyPhoneHasNothingToAsk() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let summary = try await comeBack(journal)
      #expect(summary.count == 0)
      #expect(try await finish(journal, .add, summary).isEmpty)
      #expect(try await journal.load().map(\.id) == [shared.id])
    }
  }

  @Test(arguments: [JoinChoice.add, .archive])
  func onlyEntriesTheLogLacksAreAskedAbout(_ choice: JoinChoice) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let own = CareEvent(kind: .bottle(amount: nil))
      let removed = CareEvent(kind: .diaper(.dirty))
      let removal = CareEvent(kind: .correction(entryID: removed.id, replacement: nil))
      // The shared one came from a backup of the old phone.
      #expect(try await journal.merge([line(shared)]).appended == 1)
      for event in [own, removed, removal] { try await journal.append(event) }
      let summary = try await comeBack(journal)
      #expect(summary.count == 1 && summary.missing == [own.id])
      #expect(try await finish(journal, choice, summary) == (choice == .add ? [own.id] : []))
      let kept = try await journal.load().map(\.id)
      #expect(kept.contains(shared.id) && kept.contains(own.id) == (choice == .add))
    }
  }

  @Test(arguments: [false, true])
  func sameNumberOfOtherEntriesAsksAgain(interrupted: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let date = Date.now
      let first = CareEvent(date: date, kind: .diaper(.wet))
      try await journal.append(first)
      let asked = try await comeBack(journal)
      if interrupted {
        try await journal.record(
          JoinReceipt(
            logID: scope.logID, choice: .add, summary: asked, completed: false, conflictCount: nil,
            accountID: scope.accountID, enrollmentID: mine, removedRoots: []), joinID: mine,
          scope: scope)
      }
      let second = CareEvent(date: date, kind: .diaper(.dirty))
      try await journal.append(
        CareEvent(kind: .correction(entryID: first.id, replacement: nil)))
      try await journal.append(second)
      let error = await #expect(throws: JoinHistoryChanged.self) {
        _ = try await finish(journal, .add, asked)
      }
      let latest = try #require(error?.latest)
      #expect(latest.count == asked.count && latest.firstDay == asked.firstDay)
      #expect(latest.missing == [second.id])
      #expect(await store.uploads.isEmpty)
      #expect(try await finish(journal, .add, latest) == [second.id])
    }
  }

  @Test func interruptedAnswerFinishesOnce() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let own = CareEvent(kind: .bottle(amount: nil))
      try await journal.append(own)
      let asked = try await comeBack(journal)
      try await journal.record(
        JoinReceipt(
          logID: scope.logID, choice: .add, summary: asked, completed: false, conflictCount: nil,
          accountID: scope.accountID, enrollmentID: mine, removedRoots: []), joinID: mine,
        scope: scope)
      let relaunched = Journal(url: url)
      #expect(try await finish(relaunched, .add, asked) == [own.id])
      #expect(try await finish(relaunched, .add, asked) == [own.id])
    }
  }

  @Test func codeAfterAnUnfinishedReturnAsksAboutEverything() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.merge([line(shared)]).appended == 1)
      try await journal.append(CareEvent(kind: .bottle(amount: nil)))
      #expect(try await comeBack(journal).count == 1)
      #expect(try await journal.returnToLog(joinID: mine, scope: scope) == .first)
      let whole = try await journal.joinSummary()
      #expect(whole.count == 2 && whole.missing == nil)
      #expect(try await journal.joinSummary(scope) == whole)
    }
  }
}
