import Foundation
import Testing

@testable import Core

struct JournalImportTests {
  private func event(_ minutes: Int, _ kind: CareEvent.Kind) -> CareEvent {
    CareEvent(date: Date(timeIntervalSinceReferenceDate: Double(minutes * 60)), kind: kind)
  }

  private func nursing(_ start: Int, _ end: Int) -> ImportedEntry {
    let root = event(start, .nursingStart(side: .both))
    return ImportedEntry(
      kind: .nursing, events: [root, event(end, .nursingStop(startID: root.id))])
  }

  private func file(_ entries: [ImportedEntry]) -> HuckleberryFile {
    HuckleberryFile(
      entries: entries, duplicateRows: 0, runningFeeds: 0, diaperSizes: 0,
      diaperColors: 0, diaperConsistencies: 0)
  }

  @Test func backfillPreservesLiveTimerHistoryBytesAndSummary() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let oldBottle = event(2, .bottle(amount: nil))
      let feed = nursing(0, 3)
      let input = file([ImportedEntry(kind: .bottle, events: [oldBottle]), feed])
      let preview = try await journal.previewImport(input)
      #expect(preview.count == 2 && !FileManager.default.fileExists(atPath: url.path))

      let bottle = event(10, .bottle(amount: nil, milk: .formula))
      let timer = event(11, .nursingStart(side: .right))
      try await journal.append(bottle)
      try await journal.append(timer)
      let existing = try Data(contentsOf: url)
      let torn = Data("torn".utf8)
      try (existing + torn).write(to: url)

      #expect(try await journal.confirmImport(preview) == 2)
      let saved = try Data(contentsOf: url)
      #expect(saved.starts(with: existing) && saved.suffix(torn.count) == torn)
      let events = try await journal.load()
      #expect(events.count == 5 && events[2].hlc > events[1].hlc)
      let summary = Summary(events: events)
      #expect(summary.openSessions.map(\.id) == [timer.id])
      #expect(summary.lastBottle?.id == bottle.id)
      #expect(summary.lastNursing?.id == feed.events.first?.id)
      #expect(summary.lastNursingEnd == feed.events.last?.date)
      #expect(try await journal.previewImport(input).alreadyImported == 2)
      #expect(try await journal.confirmImport(preview) == 0)
      #expect(try Data(contentsOf: url) == saved)
    }
  }

  @Test func newerHistoryBlocksBothPreviewAndConfirmationWithoutWriting() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let input = file([nursing(0, 3)])
      let preview = try await journal.previewImport(input)
      try await journal.prepareFile()
      let bytes = Data("{\"v\":3,\"id\":\"\(UUID())\"}\n".utf8)
      try bytes.write(to: url)
      await #expect(throws: JournalError.unsupportedHistory) {
        try await journal.previewImport(input)
      }
      await #expect(throws: JournalError.unsupportedHistory) {
        try await journal.confirmImport(preview)
      }
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func overlappingPreviewsRecheckSharedEntries() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let shared = nursing(1, 2)
      let extra = ImportedEntry(kind: .diaper, events: [event(3, .diaper(.wet))])
      let small = try await journal.previewImport(file([shared]))
      let large = try await journal.previewImport(file([extra, shared]))
      #expect(try await journal.confirmImport(small) == 1)
      #expect(try await journal.confirmImport(large) == 1)
      #expect(try await journal.load().count == 3)
    }
  }

  @Test func changedSessionsOrPartialRecordsRejectWholePreview() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pair = nursing(1, 4)
      let note = ImportedEntry(kind: .note, events: [event(1, .note("Synthetic"))])
      let preview = try await journal.previewImport(file([note, pair]))
      let local = event(2, .nursingStart(side: .right))
      try await journal.append(local)
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.confirmImport(preview)
      }
      #expect(try await journal.load() == [local])

      try await withJournalFile { otherURL in
        let other = Journal(url: otherURL)
        try await other.append(pair.events[0])
        await #expect(throws: JournalError.restoreConflict) {
          try await other.confirmImport(preview)
        }
        #expect(try await other.load() == [pair.events[0]])
      }
    }
  }

  @Test func incomingPumpIntervalsRejectOverlapButAllowAdjacentSessions() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      func pump(_ end: Int) -> ImportedEntry {
        ImportedEntry(kind: .pump, events: [event(end, .pump(amount: nil, duration: 120))])
      }
      await #expect(throws: JournalError.invalidCorrection(.overlapsPump)) {
        try await journal.previewImport(file([pump(2), pump(3)]))
      }
      let preview = try await journal.previewImport(file([pump(2), pump(4)]))
      #expect(try await journal.confirmImport(preview) == 2)
    }
  }

  @Test func previewRejectsAnOversizedEncodedNoteBeforeCreatingAFile() async throws {
    try await withJournalFile { url in
      let text = String(repeating: "👩‍👩‍👧‍👦", count: 200)
      let oversized = ImportedEntry(kind: .note, events: [event(1, .note(text))])
      await #expect(throws: JournalError.lineTooLong) {
        try await Journal(url: url).previewImport(file([oversized]))
      }
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
  }

  @Test func heldStopsAndChangedTimesNeverAttachToImportedRoots() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let pair = nursing(2, 4)
      let root = pair.events[0]
      let preview = try await journal.previewImport(file([pair]))
      let early = event(1, .nursingStop(startID: root.id))
      let bytes = try Journal.line(for: early)
      let line = try #require(String(data: bytes, encoding: .utf8))
      #expect(try await journal.merge([line]).appended == 1)
      await #expect(throws: JournalError.restoreConflict) {
        try await journal.confirmImport(preview)
      }
      #expect(try await journal.load() == [early])

      let shifted = CareEvent(
        id: root.id, date: root.date.addingTimeInterval(3600), kind: root.kind)
      try await journal.append(shifted)
      await #expect(throws: JournalError.restoreConflict) {
        try await journal.previewImport(file([pair]))
      }
      #expect(try await journal.load() == [early, shifted])
    }
  }

  @Test func readbackFailureKeepsOriginalBytesAndClock() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(event(2, .diaper(.wet)))
      let original = try Data(contentsOf: url)
      let directory = url.deletingLastPathComponent()
      let state = directory.appendingPathComponent("sync-state.json")
      let clock = try Data(contentsOf: state)
      let faulty = Journal(url: url) { stage, offset in
        #expect(stage != url && offset == 0)
        let live = try Data(contentsOf: url)
        #expect(live == original)
        return Data()
      }
      let preview = try await faulty.previewImport(file([nursing(3, 5)]))
      await #expect(throws: JournalError.verificationFailed) {
        try await faulty.confirmImport(preview)
      }
      #expect(try Data(contentsOf: url) == original)
      #expect(try Data(contentsOf: state) == clock)
      let stage = await faulty.stageURL
      #expect(!FileManager.default.fileExists(atPath: stage.path))
    }
  }
}
