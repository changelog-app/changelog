import Observation

enum AccountState {
  case notConfigured, signedOut, signedIn
}

@MainActor
protocol AccountService: AnyObject, Observable {
  var state: AccountState { get }
  func signIn() async throws
  func signOut() async throws
  func deleteAccount(eraseThisIPhone: Bool) async throws
}

enum AccountRequestError: Error {
  case unavailable, incompleteAuthorization
  case deletionStatus(Int)
}

typealias AccountCleanup = @MainActor (_ eraseThisIPhone: Bool) async throws -> Void

@MainActor @Observable
final class SessionAccountService: AccountService {
  private(set) var state: AccountState
  private let authenticate: @MainActor () async throws -> Void
  private let logout: @MainActor () async throws -> Void
  private let deleteRemote: @MainActor () async throws -> Void
  private let cleanup: AccountCleanup
  private var busy = false
  @ObservationIgnored private var currentSession: (@MainActor () -> Bool)?
  @ObservationIgnored private var sessionTask: Task<Void, Never>?

  init(
    state: AccountState,
    authenticate: @escaping @MainActor () async throws -> Void,
    logout: @escaping @MainActor () async throws -> Void,
    deleteRemote: @escaping @MainActor () async throws -> Void,
    cleanup: @escaping AccountCleanup
  ) {
    self.state = state
    self.authenticate = authenticate
    self.logout = logout
    self.deleteRemote = deleteRemote
    self.cleanup = cleanup
  }

  deinit {
    sessionTask?.cancel()
  }

  func observeSession<Event: Sendable>(
    changes: AsyncStream<Event>, signedIn: @escaping @MainActor () -> Bool
  ) {
    sessionTask?.cancel()
    currentSession = signedIn
    sessionTask = Task { [weak self] in
      for await _ in changes {
        guard let self, !Task.isCancelled else { return }
        if !busy { updateSession() }
      }
    }
  }

  private func updateSession() {
    guard let currentSession else { return }
    state = currentSession() ? .signedIn : .signedOut
  }

  private func finishOperation() {
    busy = false
    updateSession()
  }

  func signIn() async throws {
    guard state == .signedOut, !busy else { throw AccountRequestError.unavailable }
    busy = true
    defer { finishOperation() }
    try await authenticate()
    state = .signedIn
  }

  func signOut() async throws {
    guard state == .signedIn, !busy else { throw AccountRequestError.unavailable }
    busy = true
    defer { finishOperation() }
    try await finish(erase: false)
  }

  func deleteAccount(eraseThisIPhone: Bool) async throws {
    guard state == .signedIn, !busy else { throw AccountRequestError.unavailable }
    busy = true
    defer { finishOperation() }
    do {
      try await deleteRemote()
    } catch AccountRequestError.deletionStatus(410) {
      // The server may have deleted the account before its previous response arrived.
    }
    try await finish(erase: eraseThisIPhone)
  }

  private func finish(erase: Bool) async throws {
    // Keep credentials available for a retry if local storage fails to clear.
    try await cleanup(erase)
    try await logout()
    state = .signedOut
  }
}
