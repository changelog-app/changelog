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

  @Test func invalidRecordsRejectWholeBatch() async throws {
    try await withJournalFile { url in
      let journal = Journal(url: url)
      let start = event(1, .nursingStart(side: .left))
      let stop = event(5, .nursingStop(startID: start.id))
      try await journal.append(start)
      try await journal.append(stop)
      let bytes = try Data(contentsOf: url)
      let extra = event(0, .diaper(.mixed))
      let collision = CareEvent(id: stop.id, date: stop.date, kind: .diaper(.wet))
      let correctionID = UUID()
      let recursive = CareEvent(
        id: correctionID, date: extra.date,
        kind: .correction(entryID: extra.id, replacement: nil, observed: [extra.id, correctionID]))
      for batch in [
        [extra, extra], [extra, collision], [extra, recursive],
        [start.stamped(.init(wall: 0, counter: 1))],
        [extra, event(6, .pumpStop(startID: start.id))],
        [
          extra,
          event(6, .pumpAmount(stopID: UUID(), amount: .init(value: -1, unit: .milliliters))),
        ],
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
}

extension JournalRestoreTests {
  @Test(arguments: 0..<27)
  func twoPhoneHistoriesRoundTrip(scenario: Int) async throws {
    try await withJournalFile { source in
      try await withJournalFile { peer in
        let first = Journal(url: source)
        let second = Journal(url: peer)
        let root = event(1, .note("Original"))
        try await first.append(root)
        let base = try await first.eventsForBackup()
        #expect(try await second.merge(syncLines(base)).appended == 1)

        // Each phone independently keeps, deletes, or edits the shared entry.
        let choices: [Entry?] = [nil, .note(date: root.date, text: "Revised")]
        let journals = [first, second]
        for (index, choice) in [scenario % 3, scenario / 3 % 3].enumerated() where choice > 0 {
          let correction = event(
            Double(index + 2),
            .correction(entryID: root.id, replacement: choices[choice - 1], observed: [root.id]))
          #expect(try await journals[index].append(correction) == .saved)
        }
        let start = event(4, .nursingStart(side: .left))
        let stop = event(5, .nursingStop(startID: start.id))
        try await first.append(start)
        try await first.append(stop)
        let left = try await first.eventsForBackup()
        let right = try await second.eventsForBackup()
        switch scenario / 9 {
        case 0:
          _ = try await first.merge(syncLines(right))
          try await assertRoundTrip(first)
          try await assertPartialRestore(from: first, into: second)
        case 1:
          _ = try await second.merge(syncLines(left))
          try await assertRoundTrip(second)
          try await assertPartialRestore(from: second, into: first)
        default:
          _ = try await second.merge(syncLines(left.reversed()))
          try await assertRoundTrip(second)
        }
      }
    }
  }

  @Test func restoreAfterIndependentCSVImportKeepsLocalRecords() async throws {
    let csv = """
      Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
      Diaper,2026-01-05 15:20,,,,,Pee:large,,
      """
    let input = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    let root = try #require(input.entries.first?.events.first)
    try await withJournalFile { source in
      let first = Journal(url: source)
      try await first.confirmImport(first.previewImport(input))
      try await first.append(
        event(3, .correction(entryID: root.id, replacement: nil, observed: [root.id])))
      let backup = try await exported(first)
      try await withJournalFile { destination in
        let second = Journal(url: destination)
        let local = event(2, .note("Local only"))
        try await second.append(local)
        try await second.confirmImport(second.previewImport(input))
        let original = try Data(contentsOf: destination)
        let imported = try #require(try await second.load().last)
        #expect(imported.hlc != backup.first?.hlc)
        let tampered = CareEvent(id: root.id, date: root.date, kind: .diaper(.dirty))
        await #expect(throws: JournalError.restoreConflict) {
          try await second.restore([tampered] + backup.dropFirst())
        }
        #expect(try Data(contentsOf: destination) == original)
        let shiftedInput = try HuckleberryCSV.parse(
          Data(csv.utf8), timeZone: #require(TimeZone(secondsFromGMT: 3600)))
        let shifted = try #require(shiftedInput.entries.first?.events.first)
        #expect(shifted.id == root.id && shifted.date != root.date)
        await #expect(throws: JournalError.restoreConflict) {
          try await second.restore([shifted])
        }
        #expect(try Data(contentsOf: destination) == original)
        #expect(try await second.restore(backup) == 1)
        #expect(try await second.restore(backup) == 0)
        let restored = try await second.load()
        #expect(restored.count == 3)
        #expect(restored.contains { CareEvent.sameRecord($0, imported) })
        #expect(Timeline(events: restored).entries.map(\.id) == [local.id])
      }
    }
  }

  @Test func oppositeArrivalOrderKeepsLocalOrderAndRestoresMissingRecords() async throws {
    let first = event(1, .diaper(.wet))
    let second = event(2, .diaper(.mixed))
    let extra = event(3, .note("From backup"))
    try await withJournalFile { destination async throws in
      let local = Journal(url: destination)
      #expect(try await local.merge(syncLines([second, first])).appended == 2)
      #expect(try await local.restore([first, second, extra]) == 1)
      #expect(try await local.load() == [second, first, extra])
    }
  }

  @Test func exportAndRestoreHeldSyncTarget() async throws {
    let start = event(1, .nursingStart(side: .left))
    let stop = event(2, .nursingStop(startID: start.id))
    try await withJournalFile { source in
      let journal = Journal(url: source)
      #expect(try await journal.merge(syncLines([stop])).appended == 1)
      try await assertRoundTrip(journal)
      #expect(try await journal.merge(syncLines([start])).appended == 1)
      try await assertRoundTrip(journal)
    }
  }

  @Test func restoreDoesNotSplitLegacyCombinedStop() async throws {
    let nursing = event(1, .nursingStart(side: .left))
    let pump = event(2, .pumpStart)
    let nursingStop = event(3, .nursingStop(startID: nursing.id))
    let pumpStop = event(3, .pumpStop(startID: pump.id))
    let extra = event(3, .diaper(.wet))
    let combined = """
      {"date":3,"nursingStartID":"\(nursing.id)","pumpStartID":"\(pump.id)",\
      "nursingStopID":"\(nursingStop.id)","pumpStopID":"\(pumpStop.id)"}

      """
    try await withJournalFile { destination in
      let local = Journal(url: destination)
      try await local.append(nursing)
      try await local.appendUnchecked(pump)
      var original = try Data(contentsOf: destination)
      original.append(Data(combined.utf8))
      try original.write(to: destination)
      var incoming = try await local.load()
      incoming.insert(extra, at: 3)
      #expect(try await local.restore(incoming) == 1)
      #expect(try Data(contentsOf: destination).starts(with: original))
      #expect(try await local.load() == [nursing, pump, nursingStop, pumpStop, extra])
    }
  }

  private func syncLines(_ events: [CareEvent]) throws -> [String] {
    try events.map { try #require(String(bytes: Journal.line(for: $0), encoding: .utf8)) }
  }

  private func exported(_ journal: Journal) async throws -> [CareEvent] {
    let backup = try Backup(
      events: await journal.eventsForBackup(), volumeUnit: .milliliters, growthUnits: .metric)
    return try Backup.decode(backup.encoded()).events
  }

  private func assertRoundTrip(_ journal: Journal) async throws {
    let original = try await journal.load()
    let backup = try await exported(journal)
    try await withJournalFile { destination in
      let restored = Journal(url: destination)
      #expect(try await restored.restore(backup) == original.count)
      let result = try await restored.load()
      #expect(result.elementsEqual(original, by: CareEvent.sameRecord))
      #expect(Timeline(events: result).entries == Timeline(events: original).entries)
      #expect(Timeline(events: result).heldCount == Timeline(events: original).heldCount)
    }
  }

  private func assertPartialRestore(from source: Journal, into destination: Journal) async throws {
    let backup = try await exported(source)
    _ = try await destination.restore(backup)
    #expect(try await destination.restore(backup) == 0)
    let result = try await destination.load()
    #expect(result.count == backup.count)
    #expect(Timeline(events: result).entries == Timeline(events: backup).entries)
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
