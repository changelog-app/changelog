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
