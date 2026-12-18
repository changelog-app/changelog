import Foundation
import Testing

@MainActor
struct AccountLocalSignOutTests {
  @Test(arguments: [false, true])
  func eraseVerifiesLocalLogout(sessionRetained: Bool) async throws {
    let subject = "synthetic"
    var session: DeletionSession? = .init(id: UUID(), appleSubjects: [subject], canInvoke: false)
    let otherPhoneSession = try #require(session)
    let peer = SessionAccountService(
      deletion: AccountDeletion(
        store: AccountDeletionStore(), session: { otherPhoneSession },
        authorize: { throw CancellationError() }, submit: { _, _ in Issue.record("Remote delete") }),
      authenticate: {}, logout: { Issue.record("Other phone logged out") }, cleanup: { _ in })
    let deletion = AccountDeletion(
      store: AccountDeletionStore(), session: { session },
      authorize: { throw CancellationError() }, submit: { _, _ in Issue.record("Remote delete") })
    var steps = [String]()
    weak var observedPhone: SessionAccountService?
    let phone = SessionAccountService(
      deletion: deletion, authenticate: {},
      logout: {
        steps.append("logout")
        if !sessionRetained { session = nil }
      },
      cleanup: { erase in
        #expect(erase)
        steps.append("erase")
      },
      stopSync: {
        #expect(observedPhone?.state == .signedIn)
        #expect(observedPhone?.isErasing == true)
        steps.append("stop")
      }, drainWrites: { steps.append("drain") })
    observedPhone = phone
    if sessionRetained {
      await #expect(throws: AccountRequestError.self) { try await phone.erasePhone() }
      #expect(steps == ["stop", "drain", "logout"])
      #expect(phone.state == .signedIn)
    } else {
      try await phone.erasePhone()
      #expect(steps == ["stop", "drain", "logout", "erase"])
      #expect(phone.state == .signedOut)
    }
    #expect(!phone.isErasing)
    #expect(peer.state == .signedIn)
  }

  @Test(arguments: [false, true])
  func eraseKeepsUnresolvedDeletion(mismatched: Bool) async throws {
    let subject = "synthetic"
    let id = UUID()
    let pending = AccountDeletionIntent(
      project: "synthetic", accountID: mismatched ? UUID() : id, appleSubjectDigest: subject,
      eraseRequested: false, confirmed: false)
    let store = AccountDeletionStore()
    try store.save(pending)
    let deletion = AccountDeletion(
      store: store, session: { .init(id: id, appleSubjects: [subject], canInvoke: false) },
      authorize: { throw CancellationError() }, submit: { _, _ in Issue.record("Remote delete") })
    let phone = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: { Issue.record("Logged out") },
      cleanup: { _ in Issue.record("Erased unresolved request") })
    await #expect(throws: AccountRequestError.self) { try await phone.erasePhone() }
    #expect(try store.read() == pending)
    #expect(deletion.session()?.id == id)
  }

  @Test(arguments: [false, true])
  func signOutAfterServerFailureKeepsJournalsOnlyForOriginalSession(switched: Bool) async throws {
    let subject = "original"
    var session: DeletionSession? = .init(id: UUID(), appleSubjects: [subject], canInvoke: true)
    var submissions = 0
    var cleanups = [Bool]()
    let store = AccountDeletionStore()
    let deletion = AccountDeletion(
      store: store, session: { session }, authorize: { (subject, "sample") },
      submit: { _, _ in
        submissions += 1
        throw AccountRequestError.deletionStatus(502)
      })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: { session = nil },
      cleanup: { cleanups.append($0) })
    await #expect(throws: AccountRequestError.self) {
      try await account.deleteAccount(eraseThisIPhone: true)
    }
    #expect(cleanups.isEmpty)
    if switched {
      session = .init(id: UUID(), appleSubjects: ["other"], canInvoke: true)
      await #expect(throws: AccountRequestError.self) {
        try await account.finishDeletionLocally(eraseThisIPhone: false)
      }
      #expect(cleanups.isEmpty)
      #expect(account.state == .recoveryUnavailable)
      #expect(try store.read()?.confirmed == false)
    } else {
      try await account.finishDeletionLocally(eraseThisIPhone: false)
      #expect(cleanups == [false])
      #expect(account.state == .signedOut)
      #expect(try store.read() == nil)
    }
    #expect(submissions == 1)
  }

  @Test(arguments: [false, true])
  func localEraseWithUnusableTokenNeedsOptInAndFreshAppleProof(optedIn: Bool) async throws {
    let subject = "original"
    var session: DeletionSession? = .init(id: UUID(), appleSubjects: [subject], canInvoke: true)
    var proofs = [String]()
    var submissions = 0
    var cleanups = [Bool]()
    let store = AccountDeletionStore()
    let deletion = AccountDeletion(
      store: store, session: { session },
      authorize: {
        let apple = proofs.count == 1 ? "other" : subject
        proofs.append(apple)
        return (apple, "sample")
      },
      submit: { _, _ in
        submissions += 1
        throw AccountRequestError.deletionStatus(401)
      })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: { session = nil },
      cleanup: { cleanups.append($0) })
    await #expect(throws: AccountRequestError.self) {
      try await account.deleteAccount(eraseThisIPhone: optedIn)
    }
    await #expect(throws: AccountRequestError.self) {
      try await account.finishDeletionLocally(eraseThisIPhone: true)
    }
    #expect(cleanups.isEmpty)
    #expect(try store.read()?.confirmed == false)
    if optedIn {
      try await account.finishDeletionLocally(eraseThisIPhone: true)
      #expect(cleanups == [true])
      #expect(proofs == [subject, "other", subject])
      #expect(account.state == .signedOut)
    } else {
      await #expect(throws: AccountRequestError.self) {
        try await account.finishDeletionLocally(eraseThisIPhone: true)
      }
      #expect(proofs == [subject])
      #expect(cleanups.isEmpty)
    }
    #expect(submissions == 1)
  }
}
