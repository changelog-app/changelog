import Core
import Foundation
import Synchronization
import Testing

@MainActor
struct WidgetSnapshotLaunchTests {
  @Test func launchPublishesSnapshotUnlessJournalIsUnreadable() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let writes = Mutex<[WidgetSnapshot]>([])
    let publisher = SnapshotPublisher(
      write: { snapshot in writes.withLock { $0.append(snapshot) } }, reload: {})

    let start = CareEvent(kind: .nursingStart(side: nil))
    try await journal.append(start)
    let store = QuickLogStore(journal: journal, publisher: publisher)
    await store.refresh()
    #expect(store.phase == .ready)
    publisher.queue.sync {}
    let restored = writes.withLock { $0 }
    #expect(restored.map(\.lastFeedStart) == [start.date])

    try Data("invalid\n".utf8).write(to: url)
    let relaunched = QuickLogStore(journal: journal, publisher: publisher)
    await relaunched.refresh()
    #expect(relaunched.phase == .unavailable)
    publisher.queue.sync {}
    let preserved = writes.withLock { $0 }
    #expect(preserved == restored)
  }
}
