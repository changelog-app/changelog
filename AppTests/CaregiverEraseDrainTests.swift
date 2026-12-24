import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct CaregiverEraseDrainTests {
    @Test(.practiceSync) func eraseDrainsPreparationBeforeRemovingPracticeFiles() async throws {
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
      #expect(!flow.busy)
      #expect(flow.message == nil)
      try LocalErase.verifyAbsent([practice, directory.appending(path: "CaregiverMembership")])
    }

    @Test func retainedSessionCannotStartMembershipWorkDuringErase() async throws {
      let user = UUID()
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      weak var sharing: CaregiverFlow?
      let account = SessionAccountService(
        deletion: AccountDeletion(
          store: AccountDeletionStore(),
          session: { .init(id: user, appleSubjects: [], canInvoke: false) },
          authorize: { throw CancellationError() },
          submit: { _, _ in Issue.record("Remote delete") }),
        authenticate: {}, logout: {}, cleanup: { _ in Issue.record("Session retained") },
        stopSync: {
          #expect(sharing?.currentUser == nil)
          await sharing?.run("Unexpected operation") { Issue.record("Started during erase") }
        }, drainWrites: { await sharing?.drainForErase() })
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: user),
        directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "CareJournal/events.jsonl")),
        recoveryKey: { id, _, _ in id })
      sharing = flow
      await #expect(throws: AccountRequestError.self) { try await account.erasePhone() }
      #expect(flow.currentUser == user)
      #expect(account.state == .signedIn)
    }
  }
#endif
