import Foundation
import Observation
import Synchronization
import Testing

@testable import Core

private func holdJournal(
  _ journal: isolated Journal, until release: DispatchSemaphore,
  started: CheckedContinuation<Void, Never>
) {
  started.resume()
  #expect(release.wait(timeout: .now() + 10) == .success)
}

@MainActor
@Suite(.serialized)
struct WidgetPreferenceTests {
  enum Operation: CaseIterable { case save, refresh }

  @Test(arguments: Operation.allCases, [false, true])
  func unitChangeDuringSaveOrRefresh(_ operation: Operation, fails: Bool) async throws {
    try await CareShortcutsTests.withEnvironment { env, url in
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let journal = env.journal
      let bottle = CareEvent(kind: .bottle(amount: Volume(value: 120, unit: .milliliters)))
      let diaper = CareEvent(kind: .diaper(.wet))
      try await journal.append(bottle)
      let probe = SnapshotProbe()
      let publisher = probe.publisher(suite: suite)
      let store = QuickLogStore(journal: journal, publisher: publisher)
      await store.refresh()
      try #require(probe.snapshot?.volumeUnit == .milliliters)

      if operation == .refresh {
        if fails {
          try Data("invalid\n".utf8).write(to: url)
        } else {
          try await journal.append(diaper)
        }
      }

      let release = DispatchSemaphore(value: 0)
      await withCheckedContinuation { started in
        Task { await holdJournal(journal, until: release, started: started) }
      }
      let work = Task {
        switch operation {
        case .save: #expect(await store.save(fails ? CareEvent(kind: .note("")) : diaper) != fails)
        case .refresh: await store.refresh()
        }
      }
      await waitUntilWorking(store)
      #expect(store.phase == .working)
      defaults.set(VolumeUnit.fluidOunces.rawValue, forKey: "bottleVolumeUnit")
      await withCheckedContinuation { drained in
        DispatchQueue.main.async { drained.resume() }
      }
      #expect(probe.snapshot?.volumeUnit == .milliliters)
      release.signal()

      await work.value
      await publisher.finishPublication()
      #expect(store.phase == (operation == .refresh && fails ? .unavailable : .ready))
      #expect(probe.snapshot?.volumeUnit == .fluidOunces)
      #expect(probe.snapshot?.lastFeedStart == bottle.date)
      #expect(probe.snapshot?.lastDiaper == (fails ? nil : diaper.date))
    }
  }

  private func waitUntilWorking(_ store: QuickLogStore) async {
    guard store.phase != .working else { return }
    await withCheckedContinuation { changed in
      withObservationTracking {
        _ = store.phase
      } onChange: {
        changed.resume()
      }
    }
  }

  @Test func failedRefreshCannotRepublishAProjectionClearedByErase() async {
    let probe = SnapshotProbe()
    let publisher = probe.publisher()
    publisher.publish([CareEvent(kind: .diaper(.wet))])
    await publisher.finishPublication()
    publisher.pausePublication()
    publisher.resumePublication()
    let calls = probe.calls
    publisher.republishPreferences(nil, newerEntries: nil, generatedAt: .now)
    await publisher.finishPublication()
    #expect(probe.calls == calls)
  }

  @Test(arguments: [false, true])
  func recordOfThisPhoneLandsBeforeEachSnapshot(fails: Bool) async throws {
    enum Write: Equatable {
      case phone(PhoneWidgetState)
      case snapshot(Date?)
      case reload
    }
    let writes = Mutex<[Write]>([])
    let unit = Mutex(VolumeUnit.milliliters)
    let publisher = SnapshotPublisher(
      write: { snapshot in writes.withLock { $0.append(.snapshot(snapshot.lastDiaper)) } },
      writePhone: { phone in
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        writes.withLock { $0.append(.phone(phone)) }
      }, reload: { writes.withLock { $0.append(.reload) } },
      preferences: {
        .init(interval: 90, mode: nil, lastFixed: nil, volumeUnit: unit.withLock { $0 })
      })
    let events = [
      CareEvent(kind: .diaper(.wet)), CareEvent(kind: .pumpStart),
      CareEvent(kind: .nursingStart(side: .left)),
    ]
    let summary = Summary(events: events)
    func record(_ revision: UUID?) -> Write {
      .phone(
        PhoneWidgetState(
          summary: summary, revision: revision, estimate: .fixed(90),
          volumeUnit: unit.withLock { $0 }))
    }
    func check(_ expected: Write) async {
      await publisher.finishPublication()
      // A snapshot newer than its record would pass for shared.
      let now = writes.withLock { $0 }
      #expect(now == (fails ? [] : [expected, .snapshot(summary.lastDiaper?.date), .reload]))
      writes.withLock { $0 = [] }
    }
    publisher.publish(events)
    await check(record(events.revision))
    publisher.publish(RestoredSnapshot((events: events, newerEntries: .none)))
    await check(record(events.revision))
    unit.withLock { $0 = .fluidOunces }
    publisher.republishPreferences(nil, newerEntries: nil, generatedAt: .now)
    await check(record(events.revision))
    // After an erase, nobody knows which entries a leftover summary stands for.
    publisher.pausePublication()
    publisher.resumePublication()
    publisher.republishPreferences(summary, newerEntries: .some(.none), generatedAt: .now)
    await check(record(nil))
  }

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
    publisher.republishPreferences(
      Summary(events: [older]), newerEntries: .some(.none), generatedAt: start + 120)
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
        let snapshot = RestoredSnapshot((events: [bottle, restored], newerEntries: .none))
        publisher.publish(snapshot)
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

extension WidgetPreferenceTests {
  /// The partner's new amount arrives while an edit of the old one is on its way.
  @Test func mergedEditReachesTheWidgetAfterARefusedSave() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = Journal(url: folder.appending(path: "events.jsonl"))
    func amount(_ value: Double) -> Volume { Volume(value: value, unit: .milliliters) }
    let bottle = CareEvent(kind: .bottle(amount: amount(90)))
    func edited(_ value: Double) -> Entry { .bottle(date: bottle.date, amount: amount(value)) }
    try await journal.append(bottle)
    let probe = SnapshotProbe()
    let publisher = probe.publisher()
    let store = QuickLogStore(journal: journal, publisher: publisher)
    await store.refresh()
    try await journal.append(
      CareEvent(kind: .correction(entryID: bottle.id, replacement: edited(120))))
    #expect(await !store.correct(bottle.id, replacement: edited(60), expecting: edited(90)))
    let state = SyncStateSnapshot(confirmed: [], failed: [], pendingIDs: [], catchUpFailed: false)
    let history = try await journal.loadWithNewerEntries()
    try #require(store.events == history.events)
    await store.applyLive(history, state: state)
    await publisher.finishPublication()
    #expect(probe.snapshot?.lastFeed?.amount == 120)
    // The widget has it. Later passes without news leave it alone.
    let calls = probe.calls.count
    await store.applyLive(history, state: state)
    await publisher.finishPublication()
    #expect(probe.calls.count == calls)
  }
}
