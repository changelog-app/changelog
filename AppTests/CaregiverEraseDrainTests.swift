import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct CaregiverEraseDrainTests {
    @Test func eraseDrainsPreparationBeforeRemovingPracticeFiles() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let (started, signal) = AsyncStream<Void>.makeStream()
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: UUID()),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "CareJournal/events.jsonl")),
        recoveryKey: { id, _, _ in id },
        prepareSharing: { journal in
          signal.yield(())
          signal.finish()
          // A staged write that has already started can finish even after cancellation.
          try? await Task.sleep(for: .seconds(5))
          return try await journal.prepareSharing()
        })
      flow.startCreate()
      let prepare = Task { await flow.submit(name: "Sample") }
      for await _ in started { break }
      await flow.drainForErase()
      let practice = directory.appending(path: "MembershipPracticeJournal")
      #expect(try !LocalErase.isAbsent(practice))
      try LocalErase.remove(practice)
      await prepare.value
      try LocalErase.verifyAbsent([practice, directory.appending(path: "CaregiverMembership")])
    }
  }
#endif
