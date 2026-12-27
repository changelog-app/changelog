import Foundation
import Observation
import Supabase
import Synchronization

final class EraseAuthStorage: AuthLocalStorage {
  private enum State { case active, removing, retired }
  private let state = Mutex(State.active)
  private let storage: any AuthLocalStorage

  init(_ storage: any AuthLocalStorage = KeychainLocalStorage()) { self.storage = storage }

  func fence() { state.withLock { $0 = .removing } }
  func retire() { state.withLock { $0 = .retired } }

  func store(key: String, value: Data) throws {
    try state.withLock { phase in
      guard phase == .active else { throw AccountRequestError.unavailable }
      try storage.store(key: key, value: value)
    }
  }

  func retrieve(key: String) throws -> Data? {
    try state.withLock { phase in
      guard phase != .retired else { return nil }
      return try storage.retrieve(key: key)
    }
  }

  func remove(key: String) throws {
    try state.withLock { phase in
      if phase != .retired { try storage.remove(key: key) }
    }
  }
}

@MainActor @Observable
final class SyncClient {
  private static let live = SyncClient()
  static let override = TaskLocal<SyncClient?>(wrappedValue: nil)
  static var current: SyncClient { override.get() ?? live }
  static var shared: SupabaseClient? { current.recoveringErase ? nil : current.client }
  private let config: SyncConfig
  private let baseStorage: any AuthLocalStorage
  private let network: URLSession
  private var storage: EraseAuthStorage
  private var fenced = false
  private var recoveringErase: Bool
  private(set) var generation = 0
  @ObservationIgnored weak var account: SessionAccountService?
  @ObservationIgnored private lazy var client = makeClient()
  @ObservationIgnored private lazy var recoveryAuth = makeRecoveryAuth()

  init(
    config: SyncConfig = .current, storage: any AuthLocalStorage = KeychainLocalStorage(),
    network: URLSession = .shared
  ) {
    self.config = config
    baseStorage = storage
    self.network = network
    self.storage = EraseAuthStorage(storage)
    recoveringErase = PhoneErase.blocked
  }

  var eraseAuth: AuthClient? { recoveringErase ? recoveryAuth : client?.auth }

  func fence() {
    storage.fence()
    fenced = true
  }

  /// Works during an unfinished erase too: an older build could leave an unfinished account deletion with it.
  func signOut() async throws {
    guard let auth = eraseAuth else { throw AccountRequestError.unavailable }
    do {
      try await auth.signOut(scope: .local)
    } catch {
      // The SDK removes the Keychain session before contacting the logout endpoint.
      guard auth.currentSession == nil else { throw error }
    }
    guard auth.currentSession == nil else { throw AccountRequestError.unavailable }
  }

  // Give a new sign-in its own storage handle. SDK refreshes outlive their awaiting task.
  func prepareSignIn() {
    guard fenced || recoveringErase else { return }
    storage.retire()
    storage = EraseAuthStorage(baseStorage)
    fenced = false
    recoveringErase = false
    recoveryAuth = nil
    client = makeClient()
    generation += 1
    if let client { account?.observeSession(changes: client.auth.authStateChanges) }
  }

  private func makeClient() -> SupabaseClient? {
    guard case .configured(let url, let key) = config else { return nil }
    return SupabaseClient(
      supabaseURL: url, supabaseKey: key,
      options: .init(
        auth: .init(storage: storage, autoRefreshToken: !fenced), global: .init(session: network)))
  }

  private func makeRecoveryAuth() -> AuthClient? {
    guard case .configured(let url, let key) = config,
      let project = url.host(percentEncoded: false)?.split(separator: ".").first
    else { return nil }
    // SupabaseClient subscribes on init and can refresh even with auto-refresh off.
    return AuthClient(
      configuration: .init(
        url: url.appending(path: "auth/v1"),
        headers: ["apikey": key, "Authorization": ["Bearer", key].joined(separator: " ")],
        storageKey: "sb-\(project)-auth-token", localStorage: storage,
        fetch: { [network] in try await network.data(for: $0) }, autoRefreshToken: false))
  }
}
