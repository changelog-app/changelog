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
  static let current = SyncClient()
  static var shared: SupabaseClient? { current.client }
  private var storage = EraseAuthStorage()
  private var fenced = false
  private(set) var generation = 0
  @ObservationIgnored weak var account: SessionAccountService?
  @ObservationIgnored private lazy var client = makeClient()

  private init() {
    if PhoneErase.blocked { fence() }
  }

  func fence() {
    storage.fence()
    fenced = true
  }

  // Give a new sign-in its own storage handle. SDK refreshes outlive their awaiting task.
  func prepareSignIn() {
    guard fenced else { return }
    storage.retire()
    storage = EraseAuthStorage()
    fenced = false
    client = makeClient()
    generation += 1
    if let client { account?.observeSession(changes: client.auth.authStateChanges) }
  }

  private func makeClient() -> SupabaseClient? {
    guard case .configured(let url, let key) = SyncConfig.current else { return nil }
    return SupabaseClient(
      supabaseURL: url, supabaseKey: key,
      options: .init(auth: .init(storage: storage, autoRefreshToken: !fenced)))
  }
}
