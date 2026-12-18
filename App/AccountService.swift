import Core
import Foundation
import Observation

enum AccountState: Equatable {
  case notConfigured, signedOut, signedIn, recoveryUnavailable
  case deletionRecovery(confirmed: Bool, eraseRequested: Bool, canRetryRemote: Bool)

  var statusText: String {
    switch self {
    case .notConfigured: "Sync isn't set up in this build"
    case .signedOut: "Not signed in"
    case .signedIn: "Signed in with Apple"
    case .deletionRecovery(let confirmed, _, _):
      confirmed ? "Account deleted" : "Deletion not confirmed"
    case .recoveryUnavailable: "Can't verify the deletion request"
    }
  }
}

@MainActor
protocol AccountService: AnyObject, Observable {
  var state: AccountState { get }
  var confirmedDeletedUser: UUID? { get }
  var isErasing: Bool { get }
  func signIn() async throws
  func signOut() async throws
  func erasePhone() async throws
  func deleteAccount(eraseThisIPhone: Bool) async throws
  func finishDeletionLocally(eraseThisIPhone: Bool) async throws
}

extension AccountService {
  var confirmedDeletedUser: UUID? { nil }
}

enum AccountRequestError: Error {
  case unavailable, incompleteAuthorization, finishAccountRecovery
  case deletionStatus(Int)
}

typealias AccountCleanup = @MainActor (_ eraseThisIPhone: Bool) async throws -> Void

@MainActor @Observable
final class UnconfiguredAccountService: AccountService {
  let state = AccountState.notConfigured
  private(set) var isErasing = false
  private let erase: @MainActor () async throws -> Void

  init(erase: @escaping @MainActor () async throws -> Void) { self.erase = erase }

  convenience init(
    storeURLs: [URL], stopSync: @escaping @MainActor () async -> Void,
    drainWrites: @escaping @MainActor () async -> Void, cleanup: @escaping AccountCleanup,
    checkRecovery: @escaping @MainActor () throws -> Void,
    eraseCredentials: @escaping @MainActor () throws -> Void,
    verifyCredentials: @escaping @MainActor () throws -> Void
  ) {
    self.init {
      try checkRecovery()
      try await LocalErase(storeURLs: storeURLs).run(
        stopSync: stopSync, drainWrites: drainWrites,
        eraseCredentials: {
          try checkRecovery()
          try eraseCredentials()
        },
        verifyCredentials: {
          try checkRecovery()
          try verifyCredentials()
        }, eraseStores: { try await cleanup(true) })
    }
  }

  func erasePhone() async throws {
    guard !isErasing else { throw AccountRequestError.unavailable }
    isErasing = true
    defer { isErasing = false }
    try await erase()
  }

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
  private let storeURLs: [URL]
  private let stopSync: @MainActor () async -> Void
  private let drainWrites: @MainActor () async -> Void
  private let eraseCredentials: @MainActor () async throws -> Void
  private let verifyCredentials: @MainActor () throws -> Void
  private(set) var isErasing = false
  private var busy = false
  @ObservationIgnored private var sessionTask: Task<Void, Never>?

  var confirmedDeletedUser: UUID? {
    guard let intent = try? deletion.store.read(), intent.confirmed else { return nil }
    return intent.accountID
  }

  init(
    deletion: AccountDeletion, authenticate: @escaping @MainActor () async throws -> Void,
    logout: @escaping @MainActor () async throws -> Void, cleanup: @escaping AccountCleanup,
    storeURLs: [URL] = [], stopSync: @escaping @MainActor () async -> Void = {},
    drainWrites: @escaping @MainActor () async -> Void = {},
    eraseCredentials: (@MainActor () async throws -> Void)? = nil,
    verifyCredentials: @escaping @MainActor () throws -> Void = {}
  ) {
    self.deletion = deletion
    self.authenticate = authenticate
    self.logout = logout
    self.cleanup = cleanup
    self.storeURLs = storeURLs
    self.stopSync = stopSync
    self.drainWrites = drainWrites
    self.eraseCredentials = eraseCredentials ?? logout
    self.verifyCredentials = verifyCredentials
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
      cancelAuthorization: Bool = false, storeURLs: [URL] = [],
      stopSync: @escaping @MainActor () async -> Void = {},
      drainWrites: @escaping @MainActor () async -> Void = {}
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
        }, cleanup: cleanup, storeURLs: storeURLs, stopSync: stopSync, drainWrites: drainWrites)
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
      let original = deletion.session()?.id
      isErasing = true
      defer { isErasing = false }
      try await LocalErase(storeURLs: storeURLs).run(
        stopSync: stopSync, drainWrites: drainWrites,
        eraseCredentials: {
          guard try deletion.store.read() == nil, deletion.session()?.id == original else {
            throw AccountRequestError.unavailable
          }
          try await eraseCredentials()
        },
        verifyCredentials: {
          guard try deletion.store.read() == nil, deletion.session() == nil else {
            throw AccountRequestError.unavailable
          }
          try verifyCredentials()
        }, eraseStores: { try await cleanup(true) })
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
    updateState()
    await stopSync()
    if intent.eraseRequested { await drainWrites() }
    try deletion.checkOwner(intent)
    try await cleanup(intent.eraseRequested)
    try deletion.checkOwner(intent)
    if deletion.session() != nil { try await logout() }
    try deletion.checkOwner(intent)
    try deletion.store.save(nil)
  }
}
