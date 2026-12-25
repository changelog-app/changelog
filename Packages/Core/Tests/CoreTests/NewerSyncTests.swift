#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let legacy = """
    {"date":25,"id":"aaaaaaaa-0000-4000-8000-000000000001","kind":{"future":{"_0":"wet"}}}
    """
  private let opaque = """
    {"v":2,"id":"aaaaaaaa-0000-4000-8000-000000000002","type":"future",\
    "at":978307229000,"by":null,"hlc":[978307229000,0]}
    """

  struct NewerSyncTests {
    private let scope = SyncScope(accountID: UUID(), logID: UUID(), practice: false)
    private let join = UUID()
    private let store = RealStore()

    private func session(_ journal: Journal) throws -> SyncSession {
      try SyncSession.live(journal: journal, transport: store, scope: scope, caregiverID: join)
    }

    private func complete(_ journal: Journal) async throws {
      let summary = try await journal.joinSummary()
      #expect(summary.count == 0)
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: .add, summary: summary, lines: [], scope: scope)
    }

    @Test(arguments: [legacy, opaque, opaque.replacingOccurrences(of: "\"v\":2", with: "\"v\":3")])
    func unsupportedLineDoesNotBlockKnownChanges(_ line: String) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let journal = Journal(url: url)
          _ = try await journal.load()
          let original = Data((line + "\n").utf8)
          try original.write(to: url)
          try await complete(journal)
          let live = try session(journal)
          let root = CareEvent(kind: .diaper(.wet))
          let edit = CareEvent(
            kind: .correction(
              entryID: root.id, replacement: .diaper(date: root.date, kind: .mixed)))
          let remove = CareEvent(kind: .correction(entryID: root.id, replacement: nil))
          for event in [root, edit, remove] {
            try await journal.append(event)
            #expect(try await live.synchronize().aggregate == .synced)
          }
          #expect(await store.uploads == [root.id, edit.id, remove.id])
          #expect(try Data(contentsOf: url).starts(with: original))
          let pending = try await journal.pendingLines(only: nil)
          #expect(pending.map(\.line).contains(line) == (line == opaque))
          #expect(try await journal.pendingIDs() == pending.map(\.id))
        }
      }
    }

    @Test func existingReceiptSharesNewlyReadableLegacyEntryButNotPreJoinRemoval() async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { url in
          let journal = Journal(url: url)
          _ = try await journal.load()
          let removed = UUID()
          let second = legacy.replacingOccurrences(
            of: "aaaaaaaa-0000-4000-8000-000000000001", with: removed.uuidString)
          let delete = CareEvent(kind: .correction(entryID: removed, replacement: nil))
          let roots = legacy + "\n" + second + "\n"
          let deletion = try Journal.line(for: delete) + [10]
          try (Data(roots.utf8) + deletion).write(to: url)
          try await complete(journal)
          try await session(journal).synchronize()
          #expect(await store.uploads.isEmpty)

          // Simulate an updated decoder recognizing both v1 roots under their original IDs.
          let readable = roots.replacingOccurrences(of: "future", with: "diaper")
          try (Data(readable.utf8) + deletion).write(to: url)
          let reopened = Journal(url: url)
          let events = try await reopened.load()
          let visible = try #require(events.first)
          let undo = CareEvent(
            kind: .correction(
              entryID: removed, replacement: .diaper(date: visible.date, kind: .wet),
              observed: [delete.id]))
          try await reopened.append(undo)
          try await session(reopened).synchronize()
          #expect(await store.uploads == [visible.id])
          #expect(try await !reopened.upgradeToV2())
        }
      }
    }

    @Test func malformedOrReadableNonRemoteLineStillBlocksUpload() async throws {
      try await withJournalFile { url in
        let journal = Journal(url: url)
        _ = try await journal.load()
        let readable = opaque.replacingOccurrences(
          of: #""type":"future""#, with: #""type":"diaper","diaper":"wet""#
        ).replacingOccurrences(of: "aaaaaaaa", with: "AAAAAAAA")
        for line in ["{", readable] {
          let original = Data((line + "\n").utf8)
          try original.write(to: url)
          if line == readable { #expect(try await journal.load().count == 1) }
          await #expect(throws: JournalError.corrupted) {
            try await journal.pendingLines(only: nil)
          }
          #expect(try Data(contentsOf: url) == original)
        }
      }
    }
  }
#endif
