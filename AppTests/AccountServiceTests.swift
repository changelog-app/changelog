import Foundation
import Testing

@MainActor
struct AccountServiceTests {
  @MainActor
  private final class Credentials {
    var session: DeletionSession? = .init(id: UUID(), appleSubjects: ["original"], canInvoke: true)
    var apple = "original"
  }
  @Test(arguments: [false, true])
  func goneResponseOnRetryFinishesDeletion(erase: Bool) async throws {
    var steps = [String]()
    var attempts = 0
    let account = SessionAccountService(
      state: .signedIn, authenticate: {}, logout: { steps.append("logout") },
      deleteRemote: {
        attempts += 1
        steps.append("delete")
        throw AccountRequestError.deletionStatus(attempts == 1 ? 503 : 410)
      },
      cleanup: { choice in
        #expect(choice == erase)
        steps.append("cleanup")
      })
    await #expect(throws: AccountRequestError.self) {
      try await account.deleteAccount(eraseThisIPhone: erase)
    }
    #expect(
      account.state
        == .deletionRecovery(confirmed: false, eraseRequested: erase, canRetryRemote: true))
    #expect(steps == ["delete"])

    try await account.deleteAccount(eraseThisIPhone: erase)
    #expect(steps == ["delete", "delete", "cleanup", "logout"])
    #expect(account.state == .signedOut)
  }

  @Test func cancelledAuthorizationLeavesAccountAndJournalAlone() async {
    let account = SessionAccountService(
      state: .signedIn, authenticate: {},
      logout: { Issue.record("Unexpected logout") },
      deleteRemote: { Issue.record("Unexpected deletion") },
      cleanup: { _ in Issue.record("Unexpected cleanup") }, cancelAuthorization: true)
    await #expect(throws: CancellationError.self) {
      try await account.deleteAccount(eraseThisIPhone: true)
    }
    #expect(account.state == .signedIn)
  }

  @Test func signOutKeepsJournalAndDoesNotDeleteRemoteAccount() async throws {
    var eraseChoices = [Bool]()
    let account = SessionAccountService(
      state: .signedOut, authenticate: {}, logout: {},
      deleteRemote: { Issue.record("Unexpected deletion") },
      cleanup: { eraseChoices.append($0) })
    try await account.signIn()
    #expect(account.state == .signedIn)
    try await account.signOut()
    #expect(eraseChoices == [false])
    #expect(account.state == .signedOut)
  }

  @Test func independentSessionLossUpdatesDiagnostics() async {
    let (changes, source) = AsyncStream<Void>.makeStream()
    let (reads, didRead) = AsyncStream<Void>.makeStream()
    let fixture = Credentials()
    let deletion = AccountDeletion(
      store: .init(),
      session: {
        if fixture.session == nil { didRead.yield() }
        return fixture.session
      }, authorize: { ("a", "sample") }, submit: { _, _ in })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: {}, cleanup: { _ in })
    var iterator = reads.makeAsyncIterator()
    fixture.session = nil
    account.observeSession(changes: changes)
    source.yield()
    _ = await iterator.next()
    #expect(account.state == .signedOut)
    source.finish()
    didRead.finish()
  }

  @Test(arguments: [false, true])
  func differentAppleSubjectCannotStartOrResumeDeletion(retry: Bool) async throws {
    let id = UUID()
    let store = AccountDeletionStore()
    if retry {
      try store.save(
        .init(
          project: "synthetic", accountID: id, appleSubjectDigest: "original", eraseRequested: true,
          confirmed: false))
    }
    let deletion = AccountDeletion(
      store: store, session: { .init(id: id, appleSubjects: ["original"], canInvoke: true) },
      authorize: { ("other", "sample") }, submit: { _, _ in Issue.record("Unexpected invocation") })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: {},
      cleanup: { _ in Issue.record("Unexpected cleanup") })
    await #expect(throws: AccountRequestError.self) {
      try await account.deleteAccount(eraseThisIPhone: true)
    }
    #expect(try store.read()?.confirmed != true)
  }

  @Test(arguments: [false, true])
  func accountSwitchDuringResponseBlocksCleanup(gone: Bool) async throws {
    var id = UUID()
    let original = id
    let store = AccountDeletionStore()
    let deletion = AccountDeletion(
      store: store, session: { .init(id: id, appleSubjects: ["apple"], canInvoke: true) },
      authorize: { ("apple", "sample") },
      submit: { _, _ in
        id = UUID()
        if gone { throw AccountRequestError.deletionStatus(410) }
      })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: {},
      cleanup: { _ in Issue.record("Unexpected cleanup") })
    await #expect(throws: AccountRequestError.self) {
      try await account.deleteAccount(eraseThisIPhone: true)
    }
    #expect(account.state == .recoveryUnavailable)
    #expect(try store.read()?.accountID == original)
    #expect(try store.read()?.confirmed == false)
    await #expect(throws: AccountRequestError.self) {
      try await account.finishDeletionLocally(eraseThisIPhone: true)
    }
  }

  @Test(arguments: [false, true])
  func confirmedDeletionReopensWithoutSessionOrAutomaticErase(eraseOnRetry: Bool) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "intent.json")
    let first = SessionAccountService(
      state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
      cleanup: { _ in throw AccountRequestError.unavailable }, store: .init(url: url))
    await #expect(throws: AccountRequestError.self) {
      try await first.deleteAccount(eraseThisIPhone: true)
    }
    var choices = [Bool]()
    let reopened = SessionAccountService(
      state: .signedOut, authenticate: {}, logout: { Issue.record("No live session") },
      deleteRemote: { Issue.record("Already deleted") }, cleanup: { choices.append($0) },
      store: .init(url: url))
    #expect(choices.isEmpty)
    #expect(
      reopened.state
        == .deletionRecovery(confirmed: true, eraseRequested: true, canRetryRemote: false))
    try await reopened.finishDeletionLocally(eraseThisIPhone: eraseOnRetry)
    #expect(choices == [eraseOnRetry])
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(reopened.state == .signedOut)
  }

  @Test(arguments: [false, true])
  func localOnlyRecoveryRequiresMatchingAppleAndEraseConsent(allowedErase: Bool) async throws {
    let fixture = Credentials()
    var choices = [Bool]()
    let store = AccountDeletionStore()
    let deletion = AccountDeletion(
      store: store, session: { fixture.session }, authorize: { (fixture.apple, "sample") },
      submit: { _, _ in
        fixture.session = nil
        throw AccountRequestError.deletionStatus(502)
      })
    var reports = [String]()
    let service = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: {},
      cleanup: { choices.append($0) },
      report: EraseReport(
        erased: { subject in
          #expect((try? store.read()) != nil)
          reports.append(subject?.rawValue ?? "confirmed")
        }, finished: { reports.append("finished") }))
    await #expect(throws: AccountRequestError.self) {
      try await service.deleteAccount(eraseThisIPhone: allowedErase)
    }
    #expect(
      service.state
        == .deletionRecovery(confirmed: false, eraseRequested: allowedErase, canRetryRemote: false))
    fixture.apple = "other"
    await #expect(throws: AccountRequestError.self) {
      try await service.finishDeletionLocally(eraseThisIPhone: allowedErase)
    }
    fixture.apple = "original"
    if !allowedErase {
      await #expect(throws: AccountRequestError.self) {
        try await service.finishDeletionLocally(eraseThisIPhone: true)
      }
    }
    #expect(choices.isEmpty)
    #expect(reports.isEmpty)
    #expect(try store.read()?.confirmed == false)
    try await service.finishDeletionLocally(eraseThisIPhone: allowedErase)
    #expect(choices == [allowedErase])
    // Nobody knows whether the server deleted the account. Only an erase opens page 1.
    #expect(reports == (allowedErase ? ["account", "finished"] : ["finished"]))
    #expect(service.state == .signedOut)
  }
}
