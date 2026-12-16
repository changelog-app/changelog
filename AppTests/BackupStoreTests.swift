import Core
import Foundation
import Testing

@MainActor
struct BackupStoreTests {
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
    let store = QuickLogStore(journal: journal, publisher: probe.publisher())
    await store.refresh()
    let diaper = CareEvent(kind: .diaper(.wet))
    let backup = Backup(events: [diaper], volumeUnit: .fluidOunces, growthUnits: .imperial)
    #expect(try await store.restore(backup, defaults: defaults) == 1)
    #expect(store.entries.map(\.id) == [diaper.id])
    #expect(store.summary?.lastDiaper == diaper)
    #expect(probe.calls.suffix(2) == [.write(feed: nil, diaper: diaper.date), .reload])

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
