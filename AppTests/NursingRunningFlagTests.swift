import Core
import Foundation
import Synchronization
import Testing

@MainActor
struct NursingRunningFlagTests {
  @Test func launchRestoresRunningFlagUnlessJournalIsUnreadable() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "events.jsonl")
    let journal = Journal(url: url)
    let writes = Mutex<[Bool]>([])
    let publisher = SnapshotPublisher(
      write: { _ in }, reload: {},
      publishNursingRunning: { value in writes.withLock { $0.append(value) } })

    try await journal.append(CareEvent(kind: .nursingStart(side: nil)))
    let store = QuickLogStore(journal: journal, publisher: publisher)
    await store.refresh()
    #expect(store.phase == .ready)
    publisher.queue.sync {}
    let restored = writes.withLock { $0 }
    #expect(restored == [true])

    try Data("invalid\n".utf8).write(to: url)
    let relaunched = QuickLogStore(journal: journal, publisher: publisher)
    await relaunched.refresh()
    #expect(relaunched.phase == .unavailable)
    publisher.queue.sync {}
    let preserved = writes.withLock { $0 }
    #expect(preserved == [true])
  }
}
