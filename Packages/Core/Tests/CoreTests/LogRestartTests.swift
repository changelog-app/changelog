import Foundation
import Testing

@testable import Core

/// A log ends and a new one starts. The choice there is all of this phone's entries, or none.
struct LogRestartTests {
  private let account = UUID()
  private let mine = UUID()
  private let partner = UUID()
  private let store = RealStore()

  private struct History {
    let arrives: Set<UUID>
    let feed: [UUID]
  }

  /// One entry of each kind that can be left over from a first shared log.
  private func firstLog(_ journal: Journal) async throws -> History {
    let began = Date.now.addingTimeInterval(-7_200)
    let feed = CareEvent(date: began, kind: .nursingStart(side: .left))
    let bottle = CareEvent(date: began + 60, kind: .bottle(amount: nil))
    for event in [feed, bottle] { try await journal.append(event) }
    try await join(journal, log: UUID(), as: mine, .add)
    let stop = CareEvent(date: began + 600, kind: .nursingStop(startID: feed.id), by: mine)
    let note = CareEvent(date: began + 700, kind: .note("Sample note"), by: partner)
    let edit = CareEvent(
      date: began + 800,
      kind: .correction(
        entryID: bottle.id, replacement: .bottle(date: began + 90, amount: nil),
        observed: [bottle.id]), by: partner)
    let removed = CareEvent(date: began + 900, kind: .diaper(.wet), by: partner)
    let removal = CareEvent(
      kind: .correction(entryID: removed.id, replacement: nil, observed: [removed.id]), by: mine)
    let running = CareEvent(date: began + 1_000, kind: .pumpStart, by: mine)
    for event in [stop, note, edit, removed, removal, running] { try await journal.append(event) }
    return History(
      arrives: [feed.id, stop.id, bottle.id, edit.id, note.id], feed: [feed.id, stop.id])
  }

  private func join(
    _ journal: Journal, log: UUID, as enrollment: UUID, _ choice: JoinChoice, lines: [String] = []
  ) async throws {
    try await journal.finishJoin(
      logID: log, joinID: enrollment, choice: choice, summary: journal.joinSummary(), lines: lines,
      scope: SyncScope(accountID: account, logID: log, practice: false))
  }

  private func session(_ journal: Journal, log: UUID, as enrollment: UUID) throws -> SyncSession {
    try SyncSession.live(
      journal: journal, transport: store,
      scope: SyncScope(accountID: account, logID: log, practice: false), caregiverID: enrollment)
  }

  @Test(arguments: [JoinChoice.add, .archive])
  func newLogGetsAllOrNothingFromTheLastOne(_ choice: JoinChoice) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let history = try await firstLog(journal)
      let before = try await journal.load().count
      let log = UUID()
      let next = UUID()
      try await join(journal, log: log, as: next, choice)
      let live = try session(journal, log: log, as: next)
      #expect(try await live.synchronize().aggregate == .synced)
      #expect(try await live.diagnostics().pendingCount == 0)
      if choice == .add {
        #expect(await Set(store.uploads) == history.arrives)
        #expect(await store.uploads.count == history.arrives.count)
        #expect(await store.requests.contains { Set($0).isSuperset(of: history.feed) })
      } else {
        #expect(await store.uploads.isEmpty)
        // A running timer isn't history yet.
        #expect(try await journal.archivedEvents(logID: next).count == before - 1)
        #expect(try await journal.load().map(\.kind) == [.pumpStart])
      }
    }
  }

  @Test func bothPhonesBringTheSameEntriesOnce() async throws {
    try await withJournalFile { url in
      let first = Journal(url: url)
      let history = try await firstLog(first)
      let folder = url.deletingLastPathComponent().appending(path: "second")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let other = folder.appending(path: "events.jsonl")
      try FileManager.default.copyItem(at: url, to: other)
      let second = Journal(url: other)
      let log = UUID()
      let scope = SyncScope(accountID: account, logID: log, practice: false)
      let ids = [UUID(), UUID()]
      try await join(first, log: log, as: ids[0], .add)
      try await join(second, log: log, as: ids[1], .add)

      // Neither has seen the other's upload when it sends its own.
      let waiting = try await second.scopedPending(scope, author: ids[1], only: nil).joined()
      try await session(first, log: log, as: ids[0]).synchronize()
      let receipt = try await store.upload(waiting.map(\.line), scope: scope)
      #expect(
        try await second.mergeScoped(receipt.storedLines, scope: scope, author: ids[1]) == 0)

      let live = try session(second, log: log, as: ids[1])
      #expect(try await live.synchronize().aggregate == .synced)
      #expect(try await live.diagnostics().integrityConflictCount == 0)
      #expect(await Set(store.rows.map(\.cursor.id)) == history.arrives)
      #expect(await store.rows.count == history.arrives.count)
      #expect(try await second.load().count == first.load().count)
    }
  }

  @Test func summarySaysWhenSomeoneElseLoggedPartOfIt() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(CareEvent(kind: .diaper(.wet)))
      try await join(journal, log: UUID(), as: mine, .add)
      try await journal.append(CareEvent(kind: .diaper(.wet), by: mine))
      #expect(try await !journal.joinSummary().includesOthers)
      let theirs = CareEvent(kind: .note("Sample note"), by: partner)
      try await journal.append(theirs)
      #expect(try await journal.joinSummary().includesOthers)
      // Removed entries never upload.
      try await journal.append(
        CareEvent(kind: .correction(entryID: theirs.id, replacement: nil, observed: [theirs.id])))
      #expect(try await !journal.joinSummary().includesOthers)
    }
  }
}
