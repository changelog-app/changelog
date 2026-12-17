import Core
import Foundation
import Testing

@MainActor
struct BackupStoreTests {
  @Test func csvPreviewChangesNothingUntilConfirmedAndThenPublishes() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher())
    await store.refresh()
    let originalCalls = probe.calls
    let export = """
      Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
      Diaper,2026-01-05 15:20,,,,,Pee:large,,
      """
    let file = try HuckleberryCSV.parse(Data(export.utf8), timeZone: .gmt)
    let preview = try await store.previewImport(file)
    #expect(preview.count == 1)
    #expect(store.entries.isEmpty)
    #expect(try await journal.load().isEmpty)
    #expect(probe.calls == originalCalls)

    #expect(try await store.confirmImport(preview) == 1)
    let diaper = try #require(store.summary?.lastDiaper)
    #expect(store.entries.map(\.id) == [diaper.id])
    #expect(probe.calls.suffix(2) == [.write(feed: nil, diaper: diaper.date), .reload])
    #expect(try await store.previewImport(file).count == 0)
  }

  @Test func backupReadsTheJournalInsteadOfTheLastScreenSnapshot() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let external = CareEvent(kind: .note("Sample note"))
    try await journal.append(external)
    let backup = try await store.backup(volumeUnit: .milliliters, growthUnits: .imperial)
    #expect(store.entries.isEmpty)
    #expect(backup.events == [external])
    #expect(backup.volumeUnit == .milliliters)
    #expect(backup.growthUnits == .imperial)
  }

  @Test func verifiedRestoreRefreshesJournalAndUnitsIncludingOnRepeat() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher(suite: suite))
    await store.refresh()
    let diaper = CareEvent(kind: .diaper(.wet))
    let backup = Backup(events: [diaper], volumeUnit: .fluidOunces, growthUnits: .imperial)
    #expect(try await store.restore(backup, defaults: defaults) == 1)
    #expect(store.entries.map(\.id) == [diaper.id])
    #expect(store.summary?.lastDiaper == diaper)
    #expect(probe.calls.suffix(2) == [.write(feed: nil, diaper: diaper.date), .reload])
    #expect(probe.snapshot?.volumeUnit == .fluidOunces)

    defaults.set(VolumeUnit.milliliters.rawValue, forKey: "bottleVolumeUnit")
    defaults.set(GrowthUnits.metric.rawValue, forKey: "growthUnits")
    #expect(try await store.restore(backup, defaults: defaults) == 0)
    #expect(defaults.string(forKey: "bottleVolumeUnit") == VolumeUnit.fluidOunces.rawValue)
    #expect(defaults.string(forKey: "growthUnits") == GrowthUnits.imperial.rawValue)

    let conflict = Backup(
      events: [CareEvent(id: diaper.id, date: diaper.date, kind: .diaper(.dirty))],
      volumeUnit: .milliliters, growthUnits: .metric)
    await #expect(throws: JournalError.restoreConflict) {
      try await store.restore(conflict, defaults: defaults)
    }
    #expect(defaults.string(forKey: "bottleVolumeUnit") == VolumeUnit.fluidOunces.rawValue)
    #expect(defaults.string(forKey: "growthUnits") == GrowthUnits.imperial.rawValue)
    #expect(store.summary?.lastDiaper == diaper)
    #expect(store.phase == .ready)
  }
}
