import Foundation
import Testing

@testable import Core

func withJournalFile(_ body: (URL) async throws -> Void) async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  try await body(directory.appendingPathComponent("events.jsonl"))
}

struct JournalTests {
  @Test func pastFeedWritesLinkedEventsAndRejectsOverlapsAndDuplicates() async throws {
    try await withJournalFile { url in
      let now = Date(timeIntervalSinceReferenceDate: 600)
      let journal = Journal(url: url, now: { now })
      let start = CareEvent(date: now.addingTimeInterval(-180), kind: .nursingStart(side: .left))
      let stop = CareEvent(date: now.addingTimeInterval(-60), kind: .nursingStop(startID: start.id))
      try await journal.appendPastFeed(start: start, stop: stop)
      let stored = try await journal.load()
      #expect(stored == [start, stop])
      #expect(
        Timeline(events: stored).entries == [
          TimelineEntry(
            id: start.id, value: .nursing(start: start.date, end: stop.date, side: .left))
        ])
      let bytes = try Data(contentsOf: url)
      await #expect(throws: JournalError.duplicateEvent) {
        try await journal.appendPastFeed(start: start, stop: stop)
      }
      let overlapping = CareEvent(date: start.date, kind: .nursingStart(side: nil))
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.appendPastFeed(
          start: overlapping,
          stop: CareEvent(date: stop.date, kind: .nursingStop(startID: overlapping.id)))
      }
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.append(overlapping)
      }
      let future = CareEvent(
        date: now.addingTimeInterval(1), kind: .nursingStop(startID: overlapping.id))
      await #expect(throws: JournalError.invalidCorrection(.inFuture)) {
        try await journal.appendPastFeed(start: overlapping, stop: future)
      }
      #expect(try Data(contentsOf: url) == bytes)

      let running = CareEvent(date: now, kind: .nursingStart(side: nil))
      try await journal.append(running)
      let touching = CareEvent(date: stop.date, kind: .nursingStart(side: nil))
      await #expect(throws: JournalError.invalidCorrection(.overlapsNursing)) {
        try await journal.appendPastFeed(
          start: touching, stop: CareEvent(date: now, kind: .nursingStop(startID: touching.id)))
      }
      #expect(try await journal.load() == [start, stop, running])
    }
  }

  @Test func failedPastFeedReadBackLeavesAClosedPair() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url) { _, _ in Data() }
      let now = Date.now
      let start = CareEvent(date: now.addingTimeInterval(-120), kind: .nursingStart(side: .both))
      let stop = CareEvent(date: now, kind: .nursingStop(startID: start.id))
      await #expect(throws: JournalError.verificationFailed) {
        try await journal.appendPastFeed(start: start, stop: stop)
      }
      let recovered = try await journal.load(recovering: start)
      #expect(recovered == [start, stop])
      #expect(Summary(events: recovered).openNursing == nil)
    }
  }

  @Test func invalidGrowthAndNotesNeverAppend() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let weight = Weight(value: 9, unit: .pounds)
      let growth = CareEvent(kind: .growth(GrowthMeasurement(weight: weight)))
      let limit = String(repeating: "🌤️", count: 500)
      let note = CareEvent(kind: .note("\n \(limit) \t"))
      try await journal.append(note)
      try await journal.append(growth)
      for invalid in [
        GrowthMeasurement(),
        GrowthMeasurement(weight: Weight(value: 0, unit: .kilograms)),
        GrowthMeasurement(weight: weight, length: Length(value: -.infinity, unit: .inches)),
        GrowthMeasurement(headCircumference: Length(value: .nan, unit: .centimeters)),
        GrowthMeasurement(length: Length(value: -1, unit: .centimeters)),
        GrowthMeasurement(weight: Weight(value: .greatestFiniteMagnitude, unit: .kilograms)),
        GrowthMeasurement(length: Length(value: .greatestFiniteMagnitude, unit: .inches)),
      ] {
        await #expect(throws: JournalError.invalidGrowth) {
          try await journal.append(CareEvent(kind: .growth(invalid)))
        }
        await #expect(throws: JournalError.invalidCorrection(.invalidGrowth)) {
          try await journal.append(
            CareEvent(
              kind: .correction(
                entryID: growth.id, replacement: .growth(date: growth.date, measurement: invalid))))
        }
      }
      for text in [" \n\t ", limit + "a"] {
        await #expect(throws: JournalError.invalidNote) {
          try await journal.append(CareEvent(kind: .note(text)))
        }
        await #expect(throws: JournalError.invalidCorrection(.invalidNote)) {
          try await journal.append(
            CareEvent(
              kind: .correction(entryID: note.id, replacement: .note(date: note.date, text: text))))
        }
      }
      let events = try await journal.load()
      #expect(events == [note, growth])
      #expect(events[0].kind == .note(limit))
      let earlierClock = Journal(url: url, now: { note.date.addingTimeInterval(-60) })
      for kind in [note.kind, growth.kind] {
        await #expect(throws: JournalError.invalidCorrection(.inFuture)) {
          try await earlierClock.append(CareEvent(date: note.date, kind: kind))
        }
      }
      #expect(try await earlierClock.load() == events)
    }
  }

  @Test func growthAndNoteCorrectionsReplayWithLegacyJournal() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      _ = try await journal.load()
      let legacy =
        #"{"id":"00000000-0000-0000-0000-000000000001","date":0,"kind":{"diaper":{"_0":"wet"}}}"#
      let originalBytes = Data((legacy + "\n").utf8)
      try originalBytes.write(to: url)
      let date = Date(timeIntervalSinceReferenceDate: 60)
      let original = GrowthMeasurement(length: Length(value: 20.25, unit: .inches))
      let revised = GrowthMeasurement(headCircumference: Length(value: 36.5, unit: .centimeters))
      let growth = CareEvent(date: date, kind: .growth(original))
      let note = CareEvent(date: date, kind: .note("First draft"))
      let finalNote = Entry.note(date: date, text: "Revised draft")
      func correction(_ id: UUID, _ value: Entry?) -> CareEvent {
        CareEvent(kind: .correction(entryID: id, replacement: value))
      }
      for event in [
        growth, note, correction(note.id, .note(date: date, text: "Second draft")),
        correction(note.id, .note(date: date, text: "\nRevised draft  ")),
        correction(growth.id, .growth(date: date, measurement: revised)), correction(note.id, nil),
      ] { try await journal.append(event) }

      let hidden = try await Journal(url: url).load()
      let legacyID = try #require(hidden.first?.id)
      #expect(Timeline(events: hidden).entries.map(\.id) == [growth.id, legacyID])
      for (id, value) in [
        (growth.id, Entry.diaper(date: date, kind: .wet)), (growth.id, finalNote),
        (legacyID, .growth(date: date, measurement: revised)),
      ] {
        await #expect(throws: JournalError.invalidCorrection(.kindMismatch)) {
          try await journal.append(correction(id, value))
        }
      }
      for stale in [nil, Entry.note(date: date, text: "Second draft")] {
        await #expect(throws: JournalError.invalidCorrection(.unknownEntry)) {
          try await journal.append(correction(note.id, stale))
        }
      }
      try await journal.append(correction(note.id, finalNote))
      let timeline = try await Timeline(events: Journal(url: url).load())
      #expect(timeline.entries.map(\.id) == [note.id, growth.id, legacyID])
      #expect(timeline.entries[0].value == finalNote)
      #expect(timeline.entries[1].value == .growth(date: date, measurement: revised))
      let sections = TimelineSections.group(timeline.entries, now: date, calendar: .current)
      #expect(sections.flatMap(\.entries) == timeline.entries)
      let summary = Summary(timeline: timeline)
      #expect(summary.lastDiaper?.kind == .diaper(.wet))
      #expect(summary.lastBottle == nil && summary.openNursing == nil && summary.lastNursing == nil)
      #expect(try Data(contentsOf: url).starts(with: originalBytes))
    }
  }

  @Test func unverifiedNoteEditsAndDeletionRecoverByOriginalEventID() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url) { _, _ in Data() }
      let note = CareEvent(kind: .note("Synthetic note"))
      let edit = CareEvent(
        kind: .correction(entryID: note.id, replacement: .note(date: note.date, text: "Edited")))
      let deletion = CareEvent(kind: .correction(entryID: note.id, replacement: nil))
      for event in [note, edit, deletion] {
        await #expect(throws: JournalError.verificationFailed) { try await journal.append(event) }
        let recovered = try await journal.load(recovering: event)
        #expect(recovered.last == event)
      }
      let replay = try await journal.load()
      #expect(Timeline(events: replay).entries.isEmpty)
    }
  }

}

extension JournalTests {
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

  @Test func stopBeforeCorrectedStartIsClampedThenLaterStopsWriteNothing() async throws {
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
      // §3.3: kept and clamped to the corrected start, not rejected.
      #expect(try await journal.append(stop) == .saved)
      let timeline = try await Timeline(events: journal.load())
      #expect(timeline.entries.first?.value == .nursing(start: now, end: now, side: nil))
      #expect(timeline.session(start.id)?.clamped == true)
      let bytes = try Data(contentsOf: url)
      let atStart = CareEvent(date: now, kind: .nursingStop(startID: start.id))
      #expect(try await journal.append(atStart) == .alreadyStopped(by: nil, at: now))
      #expect(try Data(contentsOf: url) == bytes)
      await #expect(throws: JournalError.duplicateEvent) { try await journal.append(stop) }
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
      let late = CareEvent(kind: .nursingSwitch(startID: start.id, side: .left))
      #expect(try await relaunched.append(late) == .alreadyStopped(by: nil, at: stop.date))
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
      let again = CareEvent(kind: .nursingStop(startID: start.id))
      #expect(try await relaunched.append(again) == .alreadyStopped(by: nil, at: stop.date))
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
      await #expect(throws: JournalError.corrupted) {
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
