import Foundation
import Testing

@testable import Core

struct HuckleberryHistoryTests {
  @Test(arguments: [false, true])
  func legacyWeightReimportSkipsDeletedRootButRejectsNearMiss(migrate: Bool) async throws {
    let csv = """
      Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
      Growth,2026-01-05 10:00,,,7.85lbs.oz,,,,
      """
    let input = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    let id = "e5959244-4e29-840b-82f4-933d85d16881"
    let legacy = """
      {"v":2,"id":"\(id)","at":1767607200000,"by":null,"hlc":[1767607300000,1],\
      "type":"growth","measurement":{"weight":{"unit":"pounds","value":7.85}}}

      """
    try await withJournalFile { url in
      let journal = Journal(url: url)
      try await journal.prepareFile()
      try Data(legacy.utf8).write(to: url)
      let preview = try await journal.previewImport(input)
      #expect(preview.count == 0 && preview.alreadyImported == 1)
      let root = try #require(UUID(uuidString: id))
      try await journal.append(
        CareEvent(kind: .correction(entryID: root, replacement: nil, observed: [root])))
      let reopened = Journal(url: url)
      if migrate {
        try await reopened.upgradeGrowthStorage()
        #expect(try String(contentsOf: url, encoding: .utf8).contains(#""unit":"grams""#))
      }
      let before = try Data(contentsOf: url)
      let afterDelete = try await reopened.previewImport(input)
      #expect(afterDelete.count == 0 && afterDelete.alreadyImported == 1)
      #expect(try await reopened.confirmImport(afterDelete) == 0)
      #expect(Timeline(events: try await reopened.load()).entries.isEmpty)
      #expect(try Data(contentsOf: url) == before)
    }
    try await withJournalFile { url in
      let different = legacy.replacingOccurrences(of: "7.85}", with: "\(Double(7.85).nextDown)}")
      try await Journal(url: url).prepareFile()
      try Data(different.utf8).write(to: url)
      let reopened = Journal(url: url)
      if migrate { try await reopened.upgradeGrowthStorage() }
      let before = try Data(contentsOf: url)
      await #expect(throws: JournalError.restoreConflict) {
        try await reopened.previewImport(input)
      }
      #expect(try Data(contentsOf: url) == before)
    }
  }

  @Test func importedHistorySurvivesBackupWithoutResurrectingADeletedNote() async throws {
    let csv = """
      Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
      Feed,2026-01-05 20:10,2026-01-05 20:35,00:25,00:10R,Breast,00:15L,Sample note,
      Pump,2026-01-05 07:30,2026-01-05 07:45,00:15,120ml,,,,
      """
    let input = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
    try await withJournalFile { source in
      let journal = Journal(url: source)
      let preview = try await journal.previewImport(input)
      #expect(preview.counts == [.nursing: 1, .pump: 1, .note: 1])
      let first = try Date("2026-01-05T07:30:00Z", strategy: .iso8601)
      let last = try Date("2026-01-05T20:35:00Z", strategy: .iso8601)
      #expect(preview.dateRange == first...last)
      #expect(try await journal.confirmImport(preview) == 3)

      let entries = Timeline(events: try await journal.load()).entries
      let note = try #require(entries.first { if case .note = $0.value { true } else { false } })
      try await journal.append(
        CareEvent(kind: .correction(entryID: note.id, replacement: nil, observed: [note.id])))
      let backup = try Backup(
        events: await journal.eventsForBackup(), volumeUnit: .milliliters, growthUnits: .metric
      ).encoded()
      try await withJournalFile { destination async throws in
        let restored = Journal(url: destination)
        try await restored.restore(Backup.decode(backup).events)
        let again = try await restored.previewImport(input)
        #expect(again.count == 0 && again.alreadyImported == 3)
        #expect(try await restored.confirmImport(again) == 0)
        let visible = Timeline(events: try await restored.load())
        #expect(visible.entries.count == 2 && visible.openSessions.isEmpty)
        #expect(!visible.entries.contains { $0.id == note.id })
      }
    }
  }
}
