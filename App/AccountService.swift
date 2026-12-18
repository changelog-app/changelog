import Foundation
import Observation

enum AccountState: Equatable {
  case notConfigured, signedOut, signedIn, recoveryUnavailable
  case deletionRecovery(confirmed: Bool, eraseRequested: Bool, canRetryRemote: Bool)
}

@MainActor
protocol AccountService: AnyObject, Observable {
  var state: AccountState { get }
  func signIn() async throws
  func signOut() async throws
  func erasePhone() async throws
  func deleteAccount(eraseThisIPhone: Bool) async throws
  func finishDeletionLocally(eraseThisIPhone: Bool) async throws
}

enum AccountRequestError: Error {
  case unavailable, incompleteAuthorization, finishAccountRecovery
  case deletionStatus(Int)
}

typealias AccountCleanup = @MainActor (_ eraseThisIPhone: Bool) async throws -> Void

@MainActor @Observable
final class UnconfiguredAccountService: AccountService {
  let state = AccountState.notConfigured
  private let erase: @MainActor () async throws -> Void

  init(erase: @escaping @MainActor () async throws -> Void) { self.erase = erase }

  func erasePhone() async throws { try await erase() }

  func signIn() async throws { throw AccountRequestError.unavailable }
  func signOut() async throws { throw AccountRequestError.unavailable }
  func deleteAccount(eraseThisIPhone: Bool) async throws { throw AccountRequestError.unavailable }
  func finishDeletionLocally(eraseThisIPhone: Bool) async throws {
    throw AccountRequestError.unavailable
  }
}

@MainActor @Observable
final class SessionAccountService: AccountService {
  private(set) var state: AccountState
  private let authenticate: @MainActor () async throws -> Void
  private let logout: @MainActor () async throws -> Void
  private let deletion: AccountDeletion
  private let cleanup: AccountCleanup
  private let stopSync: @MainActor () async -> Void
  private let eraseCredentials: @MainActor () async throws -> Void
  private var busy = false
  @ObservationIgnored private var sessionTask: Task<Void, Never>?

  init(
    deletion: AccountDeletion, authenticate: @escaping @MainActor () async throws -> Void,
    logout: @escaping @MainActor () async throws -> Void, cleanup: @escaping AccountCleanup,
    stopSync: @escaping @MainActor () async -> Void = {},
    eraseCredentials: (@MainActor () async throws -> Void)? = nil
  ) {
    self.deletion = deletion
    self.authenticate = authenticate
    self.logout = logout
    self.cleanup = cleanup
    self.stopSync = stopSync
    self.eraseCredentials = eraseCredentials ?? logout
    self.state = (try? deletion.state()) ?? .recoveryUnavailable
  }

  #if DEBUG
    // Synthetic sessions never acquire a real credential or use the live recovery store.
    convenience init(
      state: AccountState,
      authenticate: @escaping @MainActor () async throws -> Void,
      logout: @escaping @MainActor () async throws -> Void,
      deleteRemote: @escaping @MainActor () async throws -> Void,
      cleanup: @escaping AccountCleanup,
      store: AccountDeletionStore = AccountDeletionStore(),
      cancelAuthorization: Bool = false, stopSync: @escaping @MainActor () async -> Void = {}
    ) {
      var signedIn = state == .signedIn
      let subject = "synthetic-apple"
      let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
      let deletion = AccountDeletion(
        store: store,
        session: { signedIn ? .init(id: id, appleSubjects: [subject], canInvoke: true) : nil },
        authorize: {
          if cancelAuthorization { throw CancellationError() }
          return (subject, "synthetic")
        }, submit: { _, _ in try await deleteRemote() })
      self.init(
        deletion: deletion,
        authenticate: {
          try await authenticate()
          signedIn = true
        },
        logout: {
          try await logout()
          signedIn = false
        }, cleanup: cleanup, stopSync: stopSync)
    }
  #endif

  deinit {
    sessionTask?.cancel()
  }

  func observeSession<Event: Sendable>(changes: AsyncStream<Event>) {
    sessionTask?.cancel()
    sessionTask = Task { [weak self] in
      for await _ in changes {
        guard let self, !Task.isCancelled else { return }
        if !busy { updateState() }
      }
    }
  }

  private func updateState() {
    if state != .notConfigured {
      state = (try? deletion.state()) ?? .recoveryUnavailable
    }
  }

  private func run(_ operation: @MainActor () async throws -> Void) async throws {
    guard !busy, state != .notConfigured else { throw AccountRequestError.unavailable }
    busy = true
    updateState()
    defer {
      busy = false
      updateState()
    }
    try await operation()
  }

  func signIn() async throws {
    try await run {
      guard state == .signedOut else { throw AccountRequestError.unavailable }
      try await authenticate()
    }
  }

  func signOut() async throws {
    try await run {
      guard state == .signedIn, let id = deletion.session()?.id else {
        throw AccountRequestError.unavailable
      }

      await stopSync()
      try await cleanup(false)
      guard deletion.session()?.id == id else { throw AccountRequestError.unavailable }
      try await logout()
    }
  }

  func erasePhone() async throws {
    try await run {
      guard state == .signedOut || state == .signedIn else {
        throw AccountRequestError.finishAccountRecovery
      }
      // Reentrant membership callbacks must lose their scope before the first suspension.
      state = .signedOut
      await stopSync()
      try await eraseCredentials()
      guard deletion.session() == nil else { throw AccountRequestError.unavailable }
      try await cleanup(true)
      guard try deletion.store.read() == nil, deletion.session() == nil else {
        throw AccountRequestError.unavailable
      }
    }
  }

  func deleteAccount(eraseThisIPhone: Bool) async throws {
    try await run {
      let intent = try await deletion.request(erase: eraseThisIPhone)
      try await finish(intent)
    }
  }

  func finishDeletionLocally(eraseThisIPhone: Bool) async throws {
    try await run {
      let intent = try await deletion.localChoice(erase: eraseThisIPhone)
      try await finish(intent)
    }
  }

  private func finish(_ intent: AccountDeletionIntent) async throws {
    try deletion.checkOwner(intent)
    await stopSync()
    try deletion.checkOwner(intent)
    try await cleanup(intent.eraseRequested)
    try deletion.checkOwner(intent)
    if deletion.session() != nil { try await logout() }
    try deletion.checkOwner(intent)
    try deletion.store.save(nil)
  }
}
