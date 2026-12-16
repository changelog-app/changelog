import Foundation
import Testing

@testable import Core

struct JournalRestoreTests {
  private func event(_ seconds: TimeInterval, _ kind: CareEvent.Kind) -> CareEvent {
    CareEvent(date: Date(timeIntervalSinceReferenceDate: seconds), kind: kind)
  }

  @Test func stableMergeKeepsLegacyBytesTornTailAndLocalTies() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let legacy = Data(
        #" { "id":"ace00000-0000-4000-8000-000000000001","date":5.00025,"kind":{"diaper":{"_0":"wet"}}}"#
          .appending("\n").utf8)
      let torn = Data("partial".utf8)
      try (legacy + torn).write(to: url)
      let local = try #require(try await journal.eventsForBackup().first)
      let before = event(2, .note("Earlier entry"))
      let tie = event(5, .diaper(.mixed))
      let exactTie = CareEvent(legacyID: tie.id, date: local.date, kind: tie.kind)
      let incoming = [before, local, exactTie]
      #expect(try await journal.restore(incoming) == 2)
      let bytes = try Data(contentsOf: url)
      #expect(bytes.range(of: legacy) != nil)
      #expect(bytes.suffix(torn.count) == torn)
      #expect(try await journal.eventsForBackup() == incoming)
      #expect(try await journal.restore(incoming) == 0)
      #expect(try await journal.restore(incoming.reversed()) == 0)
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func backdatedCorrectionsKeepSharedAnchors() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let earlier = event(1, .diaper(.wet))
      let existing = event(2, .diaper(.dirty))
      let note = event(5, .note("Original"))
      let revised = Entry.note(date: note.date, text: "Revised")
      let edit = event(3, .correction(entryID: note.id, replacement: revised, observed: [note.id]))
      let localOnly = event(3, .diaper(.mixed))
      for record in [existing, note, localOnly] { try await journal.append(record) }
      let savedNote = try #require(try await journal.eventsForBackup().first { $0.id == note.id })
      #expect(try await journal.restore([earlier, savedNote, edit]) == 2)
      let restored = try await journal.load()
      #expect(restored == [earlier, existing, note, localOnly, edit])
      #expect(Timeline(events: restored).entries.first { $0.id == note.id }?.value == revised)
    }
  }

  @Test func conflictingIDsAndMergedTransitionsRejectWholeBatch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = event(1, .nursingStart(side: .left))
      let stop = event(5, .nursingStop(startID: start.id))
      try await journal.append(start)
      try await journal.append(stop)
      let bytes = try Data(contentsOf: url)
      let extra = event(0, .diaper(.mixed))
      let overlap = event(2, .nursingStart(side: .right))
      let collision = CareEvent(id: stop.id, date: stop.date, kind: .diaper(.wet))
      for batch in [
        [extra, extra], [extra, collision], [extra, overlap],
        [start.stamped(.init(wall: 0, counter: 1))],
        [extra, event(6, .pumpStop(startID: start.id))],
        [extra, event(6, .correction(entryID: UUID(), replacement: nil))],
        [extra, event(6, .pump(amount: nil, duration: .greatestFiniteMagnitude))],
        [extra, event(6, .bottle(amount: Volume(value: -1, unit: .milliliters)))],
      ] {
        await #expect(throws: JournalError.restoreConflict) { try await journal.restore(batch) }
        #expect(try Data(contentsOf: url) == bytes)
      }
    }
  }

  @Test func incompleteBackupCannotDeleteALocalOnlyEntry() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let local = event(1, .note("Keep this entry"))
      try await journal.append(local)
      let bytes = try Data(contentsOf: url)
      let deletion = event(
        3, .correction(entryID: local.id, replacement: nil, observed: [local.id]))
      await #expect(throws: JournalError.restoreConflict) {
        try await journal.restore([event(2, .diaper(.wet)), deletion])
      }
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func syncedConcurrentSessionsSurviveBackupAndRepeatedStop() async throws {
    try await withJournalFile { source in
      let first = event(2, .nursingStart(side: .left))
      let second = event(3, .nursingStart(side: .right))
      let earlyStop = event(1, .nursingStop(startID: first.id))
      let journal = Journal(url: source)
      try await journal.append(first)
      let lines = try [second, earlyStop].map { record in
        let data = try JSONEncoder().encode(record)
        return try #require(String(data: data, encoding: .utf8))
      }
      #expect(try await journal.merge(lines).appended == 2)
      let original = try await journal.eventsForBackup()
      let file = try Backup(events: original, volumeUnit: .milliliters, growthUnits: .metric)
        .encoded()
      try await withJournalFile { destination async throws in
        let restored = Journal(url: destination)
        let events = try Backup.decode(file).events
        #expect(try await restored.restore(events) == 3)
        #expect(try await restored.restore(events) == 0)
        let stop = event(4, .nursingStop(startID: first.id))
        #expect(try await restored.append(stop) == .alreadyStopped(by: nil, at: first.date))
        let history = try await restored.load()
        #expect(history.elementsEqual(original, by: CareEvent.sameRecord))
        #expect(Timeline(events: history).openSessions.map(\.id) == [second.id])
      }
    }
  }

  @Test func skippedFutureRecordBlocksExportAndRestore() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let bytes = Data(#"{"v":3,"id":"ace00000-0000-4000-8000-000000000003"}"#.appending("\n").utf8)
      try bytes.write(to: url)
      await #expect(throws: JournalError.unsupportedHistory) { try await journal.eventsForBackup() }
      await #expect(throws: JournalError.unsupportedHistory) {
        try await journal.restore([event(3, .diaper(.mixed))])
      }
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func stagedReadbackFailureLeavesOriginalUntouchedAndNoSibling() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(event(1, .diaper(.mixed)))
      let original = try Data(contentsOf: url)
      let directory = url.deletingLastPathComponent()
      let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      let faulty = Journal(url: url) { stage, offset in
        #expect(stage.deletingLastPathComponent() == url.deletingLastPathComponent())
        #expect(stage != url && offset == 0)
        let live = try Data(contentsOf: url)
        #expect(live == original)
        return Data()
      }
      await #expect(throws: JournalError.verificationFailed) {
        try await faulty.restore([event(0, .diaper(.wet)), event(2, .diaper(.dirty))])
      }
      #expect(try Data(contentsOf: url) == original)
      let files = try FileManager.default.contentsOfDirectory(
        atPath: url.deletingLastPathComponent().path)
      #expect(Set(files) == Set(before))
    }
  }

  @Test func reopeningRemovesOnlyAbandonedRestoreStage() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let original = event(2, .diaper(.wet))
      try await journal.append(original)
      let sibling = url.deletingLastPathComponent().appendingPathComponent("unrelated")
      let stage = await journal.stageURL
      try Data("keep".utf8).write(to: sibling)
      try Data("interrupted".utf8).write(to: stage)
      #expect(try await Journal(url: url).load() == [original])
      #expect(!FileManager.default.fileExists(atPath: stage.path))
      #expect(try Data(contentsOf: sibling) == Data("keep".utf8))
    }
  }
}
