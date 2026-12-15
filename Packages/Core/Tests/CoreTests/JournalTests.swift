import Foundation
import Testing

@testable import Core

struct JournalTests {
  private func withJournalFile(_ body: (URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory.appendingPathComponent("events.jsonl"))
  }

  @Test func correctionsAppendWithoutRewritingHistoryAndRestoreDeletedIDs() async throws {
    try await withJournalFile { url in
      let now = Date(timeIntervalSinceReferenceDate: 60)
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now, kind: .nursingStart(side: .left))
      let entry = Entry.nursing(start: now, end: nil, side: .left)
      let hide = CareEvent(kind: .correction(entryID: start.id, replacement: nil))
      let undo = CareEvent(kind: .correction(entryID: start.id, replacement: entry))
      let stop = CareEvent(date: now, kind: .nursingStop(startID: start.id))
      try await journal.append(start)
      let originalBytes = try Data(contentsOf: url)
      try await journal.append(hide)
      #expect(try await Summary(events: journal.load()).openNursing == nil)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await journal.append(stop)
      }
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(hide) }
      await #expect(throws: JournalError.invalidCorrection(.unknownEntry)) {
        try await journal.append(
          CareEvent(kind: .correction(entryID: hide.id, replacement: entry)))
      }
      await #expect(throws: JournalError.invalidCorrection(.inFuture)) {
        try await journal.append(
          CareEvent(
            kind: .correction(
              entryID: start.id,
              replacement: .bottle(date: now.addingTimeInterval(60), amount: nil))))
      }
      try await journal.append(undo)
      try await journal.append(stop)
      let restored = try await Journal(url: url).load()
      #expect(restored == [start, hide, undo, stop])
      #expect(try Data(contentsOf: url).starts(with: originalBytes))
      #expect(Summary(events: restored).lastNursing == start)
    }
  }

  @Test func stopCannotPrecedeCorrectedStart() async throws {
    try await withJournalFile { url in
      let now = Date(timeIntervalSinceReferenceDate: 100)
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now.addingTimeInterval(-2), kind: .nursingStart(side: nil))
      let stop = CareEvent(date: now.addingTimeInterval(-1), kind: .nursingStop(startID: start.id))
      let edit = CareEvent(
        kind: .correction(
          entryID: start.id, replacement: .nursing(start: now, end: nil, side: nil)))
      try await journal.append(start)
      try await journal.append(edit)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await journal.append(stop)
      }
      #expect(try await journal.load(recovering: stop) == [start, edit])
      let atStart = CareEvent(date: now, kind: .nursingStop(startID: start.id))
      try await journal.append(atStart)
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(atStart) }
    }
  }

  @Test func switchesPersistSideWithoutRestartingTimer() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = CareEvent(kind: .nursingStart(side: nil))
      let change = CareEvent(kind: .nursingSwitch(startID: start.id, side: .right))
      let stop = CareEvent(kind: .nursingStop(startID: start.id))
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await journal.append(change)
      }
      try await journal.append(start)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await journal.append(CareEvent(kind: .nursingSwitch(startID: UUID(), side: .left)))
      }
      try await journal.append(change)
      let relaunched = Journal(url: url)
      let running = try await Summary(events: relaunched.load())
      #expect(running.openNursing == start)
      #expect(running.openSide == .right)
      try await relaunched.append(stop)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await relaunched.append(CareEvent(kind: .nursingSwitch(startID: start.id, side: .left)))
      }
      let events = try await journal.load()
      #expect(events == [start, change, stop])
      let finished = Summary(events: events)
      #expect(finished.openNursing == nil)
      #expect(finished.openSide == nil)
      #expect(finished.lastNursing == start)
      #expect(finished.lastNursingSide == .right)
    }
  }

  @Test func openAndFinishedSessionsSurviveRelaunch() async throws {
    try await withJournalFile { url in
      let first = Journal(url: url)
      let start = CareEvent(kind: .nursingStart(side: .left))
      let bottle = CareEvent(kind: .bottle(amount: nil))
      let diaper = CareEvent(kind: .diaper(.mixed))
      let stop = CareEvent(kind: .nursingStop(startID: start.id))
      for event in [start, bottle, diaper] { try await first.append(event) }

      let relaunched = Journal(url: url)
      #expect(try await Summary(events: relaunched.load()).openNursing == start)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await relaunched.append(CareEvent(kind: .nursingStop(startID: UUID())))
      }
      try await relaunched.append(stop)
      await #expect(throws: JournalError.invalidNursingTransition) {
        try await relaunched.append(CareEvent(kind: .nursingStop(startID: start.id)))
      }
      let events = try await Journal(url: url).load()
      #expect(events == [start, bottle, diaper, stop])
      let summary = Summary(events: events)
      #expect(summary.openNursing == nil)
      #expect(summary.lastNursing == start)
      #expect(summary.lastNursingEnd == stop.date)
      #expect(summary.lastBottle == bottle)
      #expect(summary.lastDiaper == diaper)
    }
  }

  @Test(arguments: [true, false])
  func tornTailIsIgnoredThenRepaired(hasCompleteLine: Bool) async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let earlier = CareEvent(kind: .diaper(.wet))
      let later = CareEvent(kind: .bottle(amount: nil))
      let expected = hasCompleteLine ? [earlier] : []
      #expect(try await journal.load().isEmpty)
      if hasCompleteLine { try await journal.append(earlier) }
      let handle = try FileHandle(forWritingTo: url)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data("{\"id\":".utf8))
      try handle.close()
      #expect(try await journal.load(recovering: later) == expected)
      try await journal.append(later)
      #expect(try await Journal(url: url).load() == expected + [later])
    }
  }

  @Test func completeCorruptLineIsNeverDiscarded() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      #expect(try await journal.load().isEmpty)
      let bytes = Data("invalid\n".utf8)
      let handle = try FileHandle(forWritingTo: url)
      try handle.write(contentsOf: bytes)
      try handle.close()
      await #expect(throws: DecodingError.self) {
        try await journal.append(CareEvent(kind: .diaper(.dirty)))
      }
      #expect(try Data(contentsOf: url) == bytes)
    }
  }

  @Test func mismatchThrowsEvenWhenBytesDecodeToSameEvent() async throws {
    try await withJournalFile { url in
      let event = CareEvent(kind: .nursingStart(side: nil))
      let journal = Journal(url: url) { url, offset in
        let bytes = try Data(contentsOf: url)
        return Data([0x20]) + bytes.dropFirst(Int(offset))
      }
      await #expect(throws: JournalError.verificationFailed) { try await journal.append(event) }
      let reloaded = try await journal.load(recovering: event)
      #expect(reloaded == [event])
      #expect(Summary(events: reloaded).openNursing == event)
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(event) }
      #expect(try await journal.load() == [event])
    }
  }

  @Test func recoveryRejectsDifferentEventWithSameID() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let event = CareEvent(kind: .diaper(.wet))
      #expect(try await journal.load(recovering: event).isEmpty)
      try await journal.append(event)
      let mismatch = CareEvent(id: event.id, date: event.date, kind: .diaper(.dirty))
      await #expect(throws: JournalError.verificationFailed) {
        try await journal.load(recovering: mismatch)
      }
      #expect(try await journal.load() == [event])
    }
  }

  @Test func rapidStartsPersistOnlyOneOpenSession() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let starts = [
        CareEvent(kind: .nursingStart(side: .right)), CareEvent(kind: .nursingStart(side: nil)),
      ]
      let accepted = try await withThrowingTaskGroup(of: CareEvent?.self) { group in
        for start in starts {
          group.addTask {
            do {
              try await journal.append(start)
              return start
            } catch JournalError.invalidNursingTransition {
              return nil
            }
          }
        }
        var saved: [CareEvent] = []
        for try await start in group {
          if let start { saved.append(start) }
        }
        return saved
      }
      let events = try await Journal(url: url).load()
      #expect(accepted.count == 1)
      #expect(events == accepted)
      #expect(Summary(events: events).openNursing == accepted.first)
    }
  }

  #if canImport(Darwin)
    @Test func loadClearsLegacyBackupExclusion() async throws {
      try await withJournalFile { url in
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)

        _ = try await Journal(url: url).load()

        let reopened = URL(fileURLWithPath: directory.path, isDirectory: true)
        let stored = try reopened.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(stored.isExcludedFromBackup != true)
      }
    }
  #endif

  #if os(iOS)
    @Test func emptyJournalAlreadyHasPrivacyAttributes() async throws {
      try await withJournalFile { url in
        #expect(try await Journal(url: url).load().isEmpty)
        let values = try url.deletingLastPathComponent().resourceValues(forKeys: [
          .isExcludedFromBackupKey
        ])
        #expect(values.isExcludedFromBackup != true)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #if targetEnvironment(simulator)
          if attributes[.protectionKey] == nil { return }
        #endif
        #expect(
          attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication
        )
      }
    }
  #endif
}
