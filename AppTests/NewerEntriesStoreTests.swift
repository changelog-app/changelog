import Foundation
import Testing

@testable import Core

@MainActor
struct NewerEntriesStoreTests {
  private func newerLine() -> Data {
    let line = """
      {"v":2,"id":"\(UUID())","at":1,"by":null,"hlc":[1,0],"type":"diaper","diaper":"future"}
      """
    return Data((line + "\n").utf8)
  }

  @Test func failedReadsKeepOnlyConfirmedCountsAndEraseClearsThem() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "CareJournal")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "events.jsonl")
    let store = QuickLogStore(
      source: .local(Journal(url: url)), widgetPublisher: .discarding,
      accountFiles: AccountJournalFiles(directory: root) {})
    let invalid = Data("invalid\n".utf8)
    try invalid.write(to: url)
    await store.refresh()
    #expect(store.newerEntries == nil)
    #expect(store.banner == .unreadable)

    try newerLine().write(to: url)
    await store.refresh()
    #expect(store.newerEntries == .count(1))
    #expect(store.banner == nil)
    try invalid.write(to: url)
    await store.refresh()
    #expect(store.newerEntries == .count(1))
    #expect(store.banner == .unreadable)
    await store.refreshAfterJoin()
    #expect(store.newerEntries == nil)
    #expect(store.banner == .unreadable)
    try (newerLine() + newerLine()).write(to: url)
    await store.refresh()
    #expect(store.newerEntries == .count(2))
    try await store.cleanUpAccount(eraseThisIPhone: true)
    #expect(store.newerEntriesMessage == nil)
  }

  /// It may be a feed. The widget can't count it, so it shows no total.
  @Test func unreadableEntryHidesTheWidgetsTotals() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    try await journal.append(CareEvent(kind: .diaper(.wet)))
    let probe = SnapshotProbe()
    let publisher = probe.publisher()
    let store = QuickLogStore(journal: journal, publisher: publisher)
    func wetInAMinute() async -> Int? {
      await publisher.finishPublication()
      return probe.snapshot?.totals(now: .now + 60)?.wet
    }
    await store.refresh()
    #expect(await wetInAMinute() == 1)
    let readable = try Data(contentsOf: url)
    let state = SyncStateSnapshot(confirmed: [], failed: [], pendingIDs: [], catchUpFailed: false)
    // One arrives while the app is open, with nothing else.
    try (readable + newerLine()).write(to: url)
    await store.applyLive(try await journal.loadWithNewerEntries(), state: state)
    #expect(await wetInAMinute() == nil)
    // Nothing published in this process yet: a setting change goes by the store.
    publisher.pausePublication()
    publisher.resumePublication()
    let calls = probe.calls.count
    store.pendingWidgetRepublish = true
    store.flushWidgetPreferenceChange()
    #expect(await wetInAMinute() == nil && probe.calls.count > calls)
    try readable.write(to: url)
    await store.applyLive(try await journal.loadWithNewerEntries(), state: state)
    #expect(await wetInAMinute() == 1)
    // A shortcut or a widget button logs outside the app.
    try (readable + newerLine()).write(to: url)
    let diaper = CareEvent(kind: .diaper(.dirty))
    _ = await CareLog.commit(diaper, journal: journal, publisher: publisher)
    #expect(await wetInAMinute() == nil)
    #expect(probe.snapshot?.marks?.count == 2)
  }

  @Test func catchUpWithoutReadableChangesAnnouncesOnlyOnceUntilClear() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let store = QuickLogStore(journal: journal, publisher: .discarding)
    await store.refresh()
    let state = SyncStateSnapshot(confirmed: [], failed: [], pendingIDs: [], catchUpFailed: false)
    try newerLine().write(to: url)
    await store.applyLive(try await journal.loadWithNewerEntries(), state: state)
    #expect(
      store.newerEntriesMessage
        == "1 entry needs a newer version of Changelog. Update the app to see everything.")
    let first = store.newerNotice.takeAnnouncement()
    #expect(first == store.newerEntriesMessage)
    await store.refresh()
    #expect(store.newerNotice.takeAnnouncement() == nil)
    try (newerLine() + newerLine()).write(to: url)
    await store.applyLive(try await journal.loadWithNewerEntries(), state: state)
    #expect(store.newerEntries == .count(2))
    #expect(store.newerNotice.takeAnnouncement() == nil)
    try Data().write(to: url)
    await store.refresh()
    #expect(store.newerEntriesMessage == nil)
    await store.applyLive(([], .some), state: state)
    #expect(
      store.newerNotice.takeAnnouncement()
        == "Some entries need a newer version of Changelog. Update the app to see everything.")
  }
}
