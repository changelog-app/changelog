import Core
import Foundation
import Supabase
import Synchronization
import Testing

@MainActor
struct EraseRecoveryAuthTests {
  private let storageKey = "sb-synthetic-auth-token"
  private final class Storage: AuthLocalStorage {
    let values = Mutex<[String: Data]>([:])
    func store(key: String, value: Data) { values.withLock { $0[key] = value } }
    func retrieve(key: String) -> Data? { values.withLock { $0[key] } }
    func remove(key: String) { values.withLock { $0[key] = nil } }
  }

  private final class Network: URLProtocol, @unchecked Sendable {
    static let user = UUID()
    static let device = UUID()
    static let requests = Mutex<[String]>([])
    static let status = Mutex(204)
    static let slow = Mutex(false)

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      do {
        let url = try #require(request.url)
        let path = url.path
        Self.requests.withLock { $0.append(path) }
        let data: Data
        let code: Int
        switch path {
        case "/auth/v1/token":
          if Self.slow.withLock({ $0 }) { Thread.sleep(forTimeInterval: 2) }
          let encoder = JSONEncoder()
          encoder.keyEncodingStrategy = .convertToSnakeCase
          encoder.dateEncodingStrategy = .iso8601
          data = try encoder.encode(Self.session(expired: false))
          code = 200
        case "/rest/v1/devices":
          #expect(request.httpMethod == "DELETE")
          let expectedHeader = ["Bearer", "rotated"].joined(separator: " ")
          #expect(request.value(forHTTPHeaderField: "Authorization") == expectedHeader)
          let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
          #expect(query.contains(.init(name: "id", value: "eq.\(Self.device.uuidString)")))
          #expect(query.contains(.init(name: "user_id", value: "eq.\(Self.user.uuidString)")))
          code = Self.status.withLock { $0 }
          if code == 0 { throw URLError(.notConnectedToInternet) }
          if Self.slow.withLock({ $0 }) { Thread.sleep(forTimeInterval: 2) }
          data = code == 204 ? Data() : Data(#"{"message":"Synthetic failure"}"#.utf8)
        default:
          Issue.record("Unexpected erase request: \(path)")
          throw URLError(.unsupportedURL)
        }
        let response = try #require(
          HTTPURLResponse(
            url: url, statusCode: code, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    static func session(expired: Bool) -> Session {
      Session(
        accessToken: expired ? "expired" : "rotated", tokenType: "bearer", expiresIn: 3600,
        expiresAt: expired ? 0 : Date.now.timeIntervalSince1970 + 3600,
        refreshToken: expired ? "original" : "replaced",
        user: User(
          id: user, appMetadata: [:], userMetadata: [:], aud: "authenticated",
          createdAt: .now, updatedAt: .now,
          identities: [
            UserIdentity(
              id: "synthetic", identityId: UUID(), userId: user, identityData: [:],
              provider: "apple", createdAt: nil, lastSignInAt: nil, updatedAt: nil)
          ]))
    }
  }

  @Test func confirmedRecoveryRefreshesBeforeFencingAndDeleting() async throws {
    for status in [204, 401, 500, 0] {
      try await checkRecovery(status: status)
    }
    try await checkRecovery(status: 204, slow: true)
  }

  private func checkRecovery(status: Int, slow: Bool = false) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let marker = root.appending(path: "PhoneErase")
    let storage = Storage()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Network.self]
    let network = URLSession(configuration: config)
    defer { network.invalidateAndCancel() }
    Network.status.withLock { $0 = status }
    Network.slow.withLock { $0 = slow }
    Network.requests.withLock { $0.removeAll() }
    let url = try #require(URL(string: "https://synthetic.example"))
    let key = "sb_publishable_synthetic"
    let member = PushDevices.Member(user: Network.user, log: UUID(), join: UUID())
    let syncConfig = SyncConfig.configured(url: url, publishableKey: key)
    try checkSignedInControl(syncConfig, network: network)

    let devices = PushDevices(
      load: { .init(device: Network.device, member: member) },
      save: { _ in
        Issue.record("Erase must not write device binding")
      },
      connect: { user in
        let auth = try #require(SyncClient.current.eraseAuth)
        return try await PushDevices.connect(
          user: user, auth: auth, url: url, key: key, network: network)
      })
    let phone = PhoneErase(
      directory: marker, flag: root.appending(path: "paused"), devices: devices,
      requests: EraseRequests(limit: slow ? .milliseconds(3500) : .seconds(5)),
      fenceSession: {
        #expect(SyncClient.current.eraseAuth?.currentSession?.accessToken == "rotated")
        SyncClient.current.fence()
      }, logout: {}, clear: { storage.remove(key: storageKey) })
    try phone.begin()
    try await PhoneErase.recordDirectory.withValue(marker) {
      storage.store(
        key: storageKey, value: try JSONEncoder().encode(Network.session(expired: true)))
      let relaunched = SyncClient(config: syncConfig, storage: storage, network: network)
      try await SyncClient.override.withValue(relaunched) {
        #expect(LiveMembershipClient().userID == nil)
        #expect(SyncClient.shared == nil)
        #expect(relaunched.eraseAuth?.currentUser?.id == Network.user)
        #expect(Network.requests.withLock { $0.isEmpty })
        let removal = try await phone.eraseCredentials()
        #expect(removal == (status == 204 && !slow ? .removed : .unconfirmed))
        #expect(Network.requests.withLock { $0 } == ["/auth/v1/token", "/rest/v1/devices"])
        try await checkSessionStaysAway(relaunched, storage)
      }
    }
  }

  /// A refresh that ends after the fence gets its answer but can't put the session back.
  private func checkSessionStaysAway(_ client: SyncClient, _ storage: Storage) async throws {
    #expect(storage.retrieve(key: storageKey) == nil)
    let auth = try #require(client.eraseAuth)
    _ = try? await auth.refreshSession(refreshToken: "original")
    #expect(Network.requests.withLock { $0.filter { $0 == "/auth/v1/token" }.count } == 2)
    #expect(storage.retrieve(key: storageKey) == nil)
  }

  private func checkSignedInControl(_ config: SyncConfig, network: URLSession) throws {
    let storage = Storage()
    storage.store(
      key: storageKey, value: try JSONEncoder().encode(Network.session(expired: false)))
    let control = SyncClient(config: config, storage: storage, network: network)
    SyncClient.override.withValue(control) {
      #expect(LiveMembershipClient().userID == Network.user)
    }
  }

  private final class Offline: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
  }

  @Test func unfinishedDeletionEndsBeforeAnUnfinishedErase() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appending(path: "PhoneErase")
    try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
    let storage = Storage()
    storage.store(key: storageKey, value: try JSONEncoder().encode(Network.session(expired: false)))
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Offline.self]
    let network = URLSession(configuration: config)
    defer { network.invalidateAndCancel() }
    let url = try #require(URL(string: "https://synthetic.example"))
    let sync = PhoneErase.recordDirectory.withValue(marker) {
      SyncClient(
        config: .configured(url: url, publishableKey: "sb_publishable_synthetic"),
        storage: storage, network: network)
    }
    let pending = AccountDeletionStore()
    try pending.save(
      .init(
        project: "synthetic", accountID: Network.user, appleSubjectDigest: "synthetic",
        eraseRequested: true, confirmed: true))
    let phone = PhoneErase(
      directory: marker, flag: root.appending(path: "paused"),
      devices: PushDevices(
        load: { nil }, save: { _ in }, connect: { _ in throw AccountRequestError.unavailable }),
      fenceSession: { sync.fence() }, logout: { try await sync.signOut() }, clear: {})
    let account = SessionAccountService(
      deletion: AccountDeletion(
        store: pending,
        session: {
          sync.eraseAuth?.currentUser.map { .init(id: $0.id, appleSubjects: [], canInvoke: true) }
        }, authorize: { throw CancellationError() }, submit: { _, _ in }),
      authenticate: {}, logout: { try await sync.signOut() }, cleanup: { _ in }, phone: phone)
    await #expect(throws: AccountRequestError.self) { try await account.erasePhone() }
    try await account.finishDeletionLocally(eraseThisIPhone: true)
    #expect(account.state == .signedOut)
    #expect(storage.retrieve(key: storageKey) == nil)
    try await account.erasePhone()
    #expect(try LocalErase.isAbsent(marker))
  }

  @Test func nextSignInRestartsSessionObservationAfterRecovery() async throws {
    let marker = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: marker) }
    try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
    let url = try #require(URL(string: "https://synthetic.example"))
    let storage = Storage()
    let sync = PhoneErase.recordDirectory.withValue(marker) {
      SyncClient(
        config: .configured(url: url, publishableKey: "sb_publishable_synthetic"),
        storage: storage)
    }
    let deletion = AccountDeletion(
      store: AccountDeletionStore(),
      session: {
        sync.eraseAuth?.currentUser.map { .init(id: $0.id, appleSubjects: [], canInvoke: true) }
      }, authorize: { throw CancellationError() }, submit: { _, _ in })
    let account = SessionAccountService(
      deletion: deletion, authenticate: {}, logout: {}, cleanup: { _ in })
    sync.account = account
    #expect(account.state == .signedOut)
    sync.fence()
    try LocalErase.remove(marker)
    storage.store(key: storageKey, value: try JSONEncoder().encode(Network.session(expired: false)))
    sync.prepareSignIn()
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while account.state != .signedIn, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(account.state == .signedIn)
  }
}
