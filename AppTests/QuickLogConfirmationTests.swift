import AppIntents
import Foundation
import Synchronization
import Testing
import WidgetKit

@testable import Core

struct QuickLogConfirmationTests {
  #if compiler(>=6.4)
    @Test func repeatRunsInAppOnly() {
      #expect(LogLastBottleIntent.allowedExecutionTargets == .main)
    }
  #endif

  @Test func unsetPositionsInheritNumberedSlotsButEmptyOverridesThem() {
    var intent = QuickLogConfiguration()
    intent.first = .wet
    intent.second = .off
    intent.third = .pump
    intent.fourth = .bottle
    intent.fifth = .dirty
    func tiles(_ family: WidgetFamily) -> [[QuickLogWidgetLayout.Tile]] {
      QuickLogWidgetLayout(
        preferences: .init(), slots: intent.slots(for: family), small: family == .systemSmall,
        nursing: false, pumping: false
      ).rows
    }
    #expect(tiles(.systemSmall) == [[.wet, .pump], [.bottle]])
    intent.topLeft = .empty
    intent.bottomRight = .dirty
    #expect(tiles(.systemSmall) == [[.bottle, .pump], [.dirty]])
    #expect(tiles(.systemMedium) == [[.wet, .pump], [.bottle, .dirty]])
  }

  private let group = URL.temporaryDirectory.appending(path: UUID().uuidString)
  private var directory: URL { group.appending(path: "Library/Application Support/WidgetSnapshot") }
  private var file: URL { directory.appending(path: "confirmation.json") }

  private func publisher() -> SnapshotPublisher {
    SnapshotPublisher(
      write: { try CareWidgetFile.write($0, in: group) }, reload: {}, confirmationContainer: group)
  }

  @Test func expiryRechecksNewTapsAndSurvivesProcessRestart() throws {
    defer { try? FileManager.default.removeItem(at: group) }
    let date = Date(timeIntervalSinceReferenceDate: 59)
    let first = try #require(CareWidgetFile.confirmation(.tap(.wet), at: date, in: group))
    #expect(first.expiry == date + 61)
    #expect(CareWidgetFile.confirmation(at: date + 1, in: group) == first)
    let second = try #require(CareWidgetFile.confirmation(.tap(.wet), at: date + 2, in: group))
    #expect(second.wet == 2)
    #expect(CareWidgetFile.confirmation(at: first.expiry, in: group) == second)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(CareWidgetFile.confirmation(at: second.expiry, in: group) == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    let boundary = try #require(
      CareWidgetFile.confirmation(.tap(.wet), at: second.expiry, in: group))
    #expect(boundary.wet == 1 && boundary.expiry == second.expiry + 60)
  }

  @Test func hidesCountsForRedactionStandByAndExpiredEntries() {
    let now = Date.now
    let taps = QuickLogConfirmation(bottle: 2, wet: 1, dirty: 1, expiry: now + 60)
    for action: QuickLogConfirmation.Action in [.bottle, .wet, .dirty] {
      #expect(taps.count(for: action, at: now, redacted: false, showsBackground: true) > 0)
      #expect(taps.count(for: action, at: now, redacted: true, showsBackground: true) == 0)
      #expect(taps.count(for: action, at: now, redacted: false, showsBackground: false) == 0)
      #expect(taps.count(for: action, at: now + 60, redacted: false, showsBackground: true) == 0)
    }
  }

  @Test func overlappingPublicationsCountSeparatelyBeforeEachReload() async throws {
    defer { try? FileManager.default.removeItem(at: group) }
    let events = [
      CareEvent(kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula))
    ]
    let counts = Mutex<[Int]>([])
    let publisher = SnapshotPublisher(
      write: { try CareWidgetFile.write($0, in: group) },
      reload: {
        guard let taps = CareWidgetFile.confirmation(in: group) else { return }
        counts.withLock { $0.append(taps.bottle + taps.wet + taps.dirty) }
      }, confirmationContainer: group)
    await withTaskGroup(of: Void.self) { tasks in
      for action: QuickLogConfirmation.Action in [.bottle, .wet, .dirty, .bottle] {
        tasks.addTask { publisher.confirming(action).publish(events) }
      }
    }
    await publisher.finishPublication()
    #expect(counts.withLock { $0 } == [1, 2, 3, 4])
    let data = try Data(contentsOf: file)
    let taps = try JSONDecoder().decode(QuickLogConfirmation.self, from: data)
    #expect(taps.bottle == 2 && taps.wet == 1 && taps.dirty == 1)
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(fields.keys) == ["bottle", "wet", "dirty", "expiry"])
    let snapshot = try Data(contentsOf: directory.appending(path: "snapshot.json"))
    _ = try JSONDecoder().decode(WidgetSnapshot.self, from: snapshot)
    let text = try #require(String(data: snapshot, encoding: .utf8))
    #expect(!text.contains("milk") && !text.contains("formula") && !text.contains("expiry"))
    publisher.publish(events)
    await publisher.finishPublication()
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @MainActor
  @Test func twoQuickBottleTapsSaveTwoEntries() async throws {
    defer { try? FileManager.default.removeItem(at: group) }
    let publisher = publisher()
    try await CareShortcutsTests.withEnvironment(publisher: publisher) { env, _ in
      let bottle = CareEvent.Kind.bottle(
        amount: Volume(value: 120, unit: .milliliters), milk: .formula)
      try await env.journal.append(CareEvent(kind: bottle))
      async let first = LogLastBottleIntent().save(env: env) { .real }
      async let second = LogLastBottleIntent().save(env: env) { .real }
      let saved = try await [first, second]
      #expect(saved == [true, true])
      let events = try await env.journal.load()
      #expect(events.map(\.kind) == [bottle, bottle, bottle])
      #expect(Set(events.map(\.id)).count == 3)
      await publisher.finishPublication()
      #expect(CareWidgetFile.confirmation(in: group)?.bottle == 2)
    }
  }

  @MainActor
  @Test func uploadKeepsConfirmationUntilForegroundOrErase() async throws {
    defer { try? FileManager.default.removeItem(at: group) }
    let publisher = publisher()
    try await CareShortcutsTests.withEnvironment(publisher: publisher) { env, _ in
      let store = QuickLogStore(journal: env.journal, publisher: publisher)
      try await QuickLogIntent(action: .wet).save(env: env) { .real }
      let history = try await env.journal.loadWithNewerEntries()
      store.project(history)
      let state = SyncStateSnapshot(
        confirmed: Set(history.events.map(\.id)), failed: [], pendingIDs: [], catchUpFailed: false)
      await store.applyLive(history, state: state)
      await publisher.finishPublication()
      #expect(CareWidgetFile.confirmation(in: group)?.wet == 1)
      publisher.clearConfirmation()
      await publisher.finishPublication()
      #expect(!FileManager.default.fileExists(atPath: file.path))
      try await QuickLogIntent(action: .dirty).save(env: env) { .real }
      #expect(CareWidgetFile.confirmation(in: group)?.dirty == 1)
      try CareWidgetFile.erase(in: group)
      #expect(!FileManager.default.fileExists(atPath: file.path))
    }
  }

  @Test(arguments: [false, true])
  func blockedEraseReloadsWithoutWritingOrConfirming(hasConfirmation: Bool) async throws {
    defer { try? FileManager.default.removeItem(at: group) }
    let stale = WidgetSnapshot(
      summary: Core.Summary(events: [CareEvent(kind: .diaper(.wet))]), generatedAt: .now)
    try CareWidgetFile.write(stale, in: group)
    if hasConfirmation {
      try #require(CareWidgetFile.confirmation(.tap(.wet), in: group) != nil)
    }
    let flag = WidgetCredentials.eraseFlag(in: group)
    let blocked: @Sendable () -> Bool = { FileManager.default.fileExists(atPath: flag.path) }
    let generation = UUID()
    let sources = CareWidgetProvider.Sources(
      projection: { .real(generation: generation) },
      selection: {
        guard !blocked() else { throw CocoaError(.fileReadNoPermission) }
        return .init(mode: .real)
      })
    let provider = CareWidgetProvider(sources: sources) { try CareWidgetFile.read(in: group) }
    let before = await provider.refreshedEntry(isPreview: false)
    try #require(before.content.snapshot == stale)

    try Data().write(to: flag)
    let reloads = Mutex(0)
    let publisher = SnapshotPublisher(
      write: { _ in Issue.record("Snapshot written during erase") },
      reload: {
        #expect(!FileManager.default.fileExists(atPath: file.path))
        reloads.withLock { $0 += 1 }
      }, confirmationContainer: group, eraseBlocked: blocked)
    publisher.confirming(.dirty).publish([CareEvent(kind: .diaper(.dirty))])
    await publisher.finishPublication()
    #expect(reloads.withLock { $0 } == 1)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let entry = await provider.refreshedEntry(isPreview: false)
    #expect(entry.content.unavailable)
    #expect(entry.content.snapshot == nil)
  }

  @Test func eraseStartingBetweenTheWritesStopsSnapshotAndConfirmation() async throws {
    defer { try? FileManager.default.removeItem(at: group) }
    try #require(CareWidgetFile.confirmation(.tap(.bottle), in: group) != nil)
    let erasing = Mutex(false)
    let reloads = Mutex(0)
    let publisher = SnapshotPublisher(
      write: { _ in Issue.record("Snapshot written during erase") },
      writePhone: { _ in erasing.withLock { $0 = true } },
      reload: { reloads.withLock { $0 += 1 } }, confirmationContainer: group,
      eraseBlocked: { erasing.withLock { $0 } })
    publisher.confirming(.bottle).publish([CareEvent(kind: .diaper(.wet))])
    await publisher.finishPublication()
    #expect(reloads.withLock { $0 } == 1)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func onlyAReadableRealSnapshotShowsAConfirmation() {
    let now = Date.now
    let taps = QuickLogConfirmation(bottle: 1, expiry: now + 90)
    func confirmed(_ content: CareWidgetContent) -> Int {
      QuickLogWidgetEntry.timeline(
        CareWidgetEntry(date: now, content: content).timeline, slots: [], confirmation: taps
      ).entries.count(where: { $0.confirmation != nil })
    }
    let summary = Core.Summary(events: [CareEvent(kind: .diaper(.wet))])
    #expect(confirmed(.ready(WidgetSnapshot(summary: summary, generatedAt: now))) > 0)
    for content: CareWidgetContent in [.empty, .unavailable, .emptyDemo, .demoMode] {
      #expect(confirmed(content) == 0)
    }
  }

  @Test func failedSnapshotCannotConfirmATap() async {
    defer { try? FileManager.default.removeItem(at: group) }
    let publisher = SnapshotPublisher(
      write: { _ in throw CocoaError(.fileWriteOutOfSpace) },
      reload: { Issue.record("Unexpected reload") }, confirmationContainer: group)
    publisher.confirming(.wet).publish([CareEvent(kind: .diaper(.wet))])
    await publisher.finishPublication()
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}
