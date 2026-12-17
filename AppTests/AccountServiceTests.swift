import Testing

@MainActor
struct AccountServiceTests {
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
    #expect(account.state == .signedIn)
    #expect(steps == ["delete"])

    try await account.deleteAccount(eraseThisIPhone: erase)
    #expect(steps == ["delete", "delete", "cleanup", "logout"])
    #expect(account.state == .signedOut)
  }

  @Test func cancelledAuthorizationLeavesAccountAndJournalAlone() async {
    let account = SessionAccountService(
      state: .signedIn, authenticate: {},
      logout: { Issue.record("Unexpected logout") },
      deleteRemote: { throw CancellationError() },
      cleanup: { _ in Issue.record("Unexpected cleanup") })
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
    let account = SessionAccountService(
      state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
    let (changes, source) = AsyncStream<Void>.makeStream()
    let (reads, didRead) = AsyncStream<Void>.makeStream()
    var iterator = reads.makeAsyncIterator()
    account.observeSession(changes: changes) {
      didRead.yield()
      return false
    }
    source.yield()
    _ = await iterator.next()
    #expect(account.state == .signedOut)
    source.finish()
    didRead.finish()
  }
}
