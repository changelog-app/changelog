import Foundation
import Testing

@testable import Core

struct BackupRefusalTests {
  private func event(_ seconds: TimeInterval, _ kind: CareEvent.Kind) -> CareEvent {
    CareEvent(date: Date(timeIntervalSinceReferenceDate: seconds), kind: kind)
  }

  @Test(arguments: [true, false])
  func unsupportedHistoryPreservesLiveAndArchiveBytes(_ removed: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.prepareFile()
      let root = event(1, .diaper(.wet))
      let line = try #require(String(data: Journal.line(for: root), encoding: .utf8))
      var bytes = Data((line.replacingOccurrences(of: "wet", with: "future") + "\n").utf8)
      if removed {
        let delete = event(2, .correction(entryID: root.id, replacement: nil, observed: [root.id]))
        bytes.append(try Journal.line(for: delete))
        bytes.append(0x0A)
      }
      try bytes.write(to: url)
      let expected: NewerEntries = removed ? .none : .count(1)
      await #expect(throws: JournalError.unsupportedHistory) { try await journal.eventsForBackup() }
      #expect(await journal.newerEntriesAfterRefusal() == expected)
      #expect(try Data(contentsOf: url) == bytes)

      let id = UUID()
      let archive = url.deletingLastPathComponent().appending(path: "archive-\(id).jsonl")
      try FileManager.default.moveItem(at: url, to: archive)
      let live = Data("{\"v\":3,\"id\":\"\(UUID())\"}\n".utf8)
      try live.write(to: url)
      await #expect(throws: JournalError.unsupportedHistory) {
        try await journal.archivedEvents(logID: id)
      }
      #expect(await journal.newerEntriesAfterRefusal(archiveID: id) == expected)
      #expect(try Data(contentsOf: archive) == bytes)
      #expect(try Data(contentsOf: url) == live)
      try FileManager.default.removeItem(at: archive)
      #expect(await journal.newerEntriesAfterRefusal(archiveID: id) == .some)
    }
  }

  /// A backup that names something only this phone has was altered: refuse all of it.
  @Test(arguments: DestinationOnly.allCases)
  func backupCannotNameWhatOnlyThisPhoneHas(_ name: DestinationOnly) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = event(1, .nursingStart(side: .left))
      try await journal.append(start)
      let edit = event(
        2,
        .correction(
          entryID: start.id, replacement: .nursing(start: start.date, end: nil, side: .right),
          observed: [start.id]))
      let stopped = event(1, .nursingStart(side: nil))
      let localStop = event(3, .nursingStop(startID: stopped.id))
      for event in [edit, stopped, localStop] {
        let line = try #require(String(data: Journal.line(for: event), encoding: .utf8))
        #expect(try await journal.merge([line]).appended == 1)
      }
      let bytes = try Data(contentsOf: url)
      let shown = try await Timeline(events: journal.load()).entries
      let root = try #require(try await journal.load().first)
      let followUp: CareEvent.Kind =
        switch name {
        case .observed:
          .correction(
            entryID: start.id,
            replacement: .nursing(start: start.date, end: start.date + 60, side: .left),
            observed: [start.id, edit.id])
        case .start: .nursingStop(startID: stopped.id)
        case .stop: .stopUndone(stopID: localStop.id)
        case .entry: .correction(entryID: stopped.id, replacement: nil)
        }
      await #expect(throws: JournalError.restoreConflict) {
        try await journal.restore([root, event(4, .diaper(.wet)), event(5, followUp)])
      }
      #expect(try Data(contentsOf: url) == bytes)
      #expect(try await Timeline(events: journal.load()).entries == shown)
    }
  }

  enum DestinationOnly: CaseIterable { case observed, start, stop, entry }

  @Test(arguments: [true, false])
  func invalidNoteEditRefusesTheBackupEvenWithoutItsEntry(_ hasEntry: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.append(event(1, .diaper(.wet)))
      let bytes = try Data(contentsOf: url)
      let note = event(2, .note("Sample note"))
      func edit(_ text: String) -> CareEvent {
        event(3, .correction(entryID: note.id, replacement: .note(date: note.date, text: text)))
      }
      let entry = hasEntry ? [note] : []
      await #expect(throws: JournalError.restoreConflict) {
        try await journal.restore(entry + [edit(" \n ")])
      }
      #expect(try Data(contentsOf: url) == bytes)
      #expect(try await journal.restore(entry + [edit("Sample edit")]) == entry.count + 1)
    }
  }
}
