import Core
import Foundation
import Testing

@MainActor
struct WidgetPreferenceTests {
  @Test func preferenceRepublishKeepsANewerVerifiedProjection() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let older = CareEvent(date: start, kind: .bottle(amount: nil))
    let newer = CareEvent(date: start + 60, kind: .bottle(amount: nil))
    let probe = SnapshotProbe()
    let publisher = probe.publisher(suite: suite)
    publisher.publish([older, newer])
    defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
    publisher.republishPreferences(Summary(events: [older]), generatedAt: start + 120)
    await publisher.finishPublication()
    #expect(probe.snapshot?.volumeUnit == .fluidOunces)
    #expect(probe.snapshot?.lastFeedStart == newer.date)
  }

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
    let calls = probe.calls.count
    let restored = CareEvent(kind: .diaper(.wet))

    do {
      _ = try await store.updateJournal { journal, publisher in
        #expect(store.phase == .working)
        defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
        await withCheckedContinuation { continuation in
          DispatchQueue.main.async { continuation.resume() }
        }
        await store.publisher.finishPublication()
        #expect(probe.snapshot?.volumeUnit == .milliliters)
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        try await journal.append(restored)
        let snapshot = RestoredSnapshot([bottle, restored])
        publisher.publish(snapshot.summary)
        return (1, snapshot)
      }
      #expect(!fails)
    } catch CocoaError.fileWriteOutOfSpace {
      #expect(fails)
    }
    await store.publisher.finishPublication()
    #expect(store.phase == .ready)
    #expect(probe.snapshot?.volumeUnit == .fluidOunces)
    #expect(probe.snapshot?.lastDiaper == (fails ? nil : restored.date))
    #expect(probe.calls.count == calls + (fails ? 2 : 4))
  }
}
