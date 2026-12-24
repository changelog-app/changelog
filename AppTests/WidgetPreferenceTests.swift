import Core
import Foundation
import Testing

@MainActor
struct WidgetPreferenceTests {
  @Test(arguments: [false, true])
  func unitChangeDuringJournalWorkPublishesWhenReady(fails: Bool) async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    let bottle = CareEvent(kind: .bottle(amount: Volume(value: 120, unit: .milliliters)))
    try await journal.append(bottle)
    let probe = SnapshotProbe()
    let store = QuickLogStore(journal: journal, publisher: probe.publisher(suite: suite))
    await store.refresh()
    await store.publisher.finishPublication()
    try #require(probe.snapshot?.volumeUnit == .milliliters)
    let restored = CareEvent(kind: .diaper(.wet))

    do {
      _ = try await store.updateJournal { journal, _ in
        #expect(store.phase == .working)
        defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
        await withCheckedContinuation { continuation in
          DispatchQueue.main.async { continuation.resume() }
        }
        await store.publisher.finishPublication()
        #expect(probe.snapshot?.volumeUnit == .milliliters)
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        try await journal.append(restored)
        return (1, RestoredSnapshot([bottle, restored]))
      }
      #expect(!fails)
    } catch CocoaError.fileWriteOutOfSpace {
      #expect(fails)
    }
    await store.publisher.finishPublication()
    #expect(store.phase == .ready)
    #expect(probe.snapshot?.volumeUnit == .fluidOunces)
    #expect(probe.snapshot?.lastDiaper == (fails ? nil : restored.date))
  }
}
