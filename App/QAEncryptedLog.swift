#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import Security
  import Synchronization
  import notify

  /// The app's own encryption and requests against the pretend server, with made-up people.
  /// Nothing here reaches the Keychain or a network.
  @MainActor
  final class QAEncryptedLog {
    final class Keys: Sendable {
      let items = Mutex<[String: Data]>([:])

      var keychain: LogKeychain {
        LogKeychain(
          group: "qa",
          calls: .init(
            copy: { [self] query in
              let name = Self.name(query)
              let found = items.withLock { $0[name] }
              return found.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
            },
            add: { [self] query in
              let (name, bytes) = (Self.name(query), Self.bytes(query))
              return items.withLock {
                guard $0[name] == nil else { return errSecDuplicateItem }
                $0[name] = bytes
                return errSecSuccess
              }
            },
            update: { [self] query, change in
              let (name, bytes) = (Self.name(query), Self.bytes(change))
              items.withLock { $0[name] = bytes }
              return errSecSuccess
            }), eraseUnfinished: { false })
      }

      private static func bytes(_ query: CFDictionary) -> Data? {
        (query as NSDictionary)[kSecValueData] as? Data
      }

      private static func name(_ query: CFDictionary) -> String {
        let query = query as NSDictionary
        let place = query[kSecAttrSynchronizable] as? Bool == true ? "iCloud" : "phone"
        return "\(place) \(query[kSecAttrAccount] as? String ?? "")"
      }
    }

    /// Runs around a request of this phone. `answered` is false before it goes out.
    typealias Hook = @MainActor (_ function: String, _ answered: Bool) async throws -> Void

    private struct SavedLog: Codable {
      let id: UUID
      let check: Data
      let started: Int64
      let members: [PretendLogServer.Member]
      let uploads: [PretendLogServer.Upload]
    }

    private struct Saved: Codable {
      let logs: [SavedLog]
      let phones: Set<PretendLogServer.Phone>
      let caregivers: [UUID: UUID]
      let keys: [String: Data]
    }

    nonisolated static let local = SyncSession.youID
    nonisolated static let peer = SyncSession.partnerID
    let server = PretendLogServer()
    let phoneKeys = Keys()
    let peerKeys = Keys()
    private let file: URL
    var hook: Hook = { _, _ in }
    var syncHook: Hook = { _, _ in }

    init(directory: URL) throws {
      file = directory.appending(path: "qa-pretend-server.json")
      guard let bytes = try? Data(contentsOf: file) else { return }
      let saved = try JSONDecoder().decode(Saved.self, from: bytes)
      server.change { state in
        for log in saved.logs {
          state.logs[log.id] = .init(
            id: log.id, check: log.check, started: log.started, members: log.members,
            uploads: log.uploads)
        }
        state.phones = saved.phones
        state.caregivers = saved.caregivers
      }
      phoneKeys.items.withLock { $0 = saved.keys }
    }

    func save() throws {
      let state = server.state
      let logs = state.logs.values.map {
        SavedLog(
          id: $0.id, check: $0.check, started: $0.started, members: $0.members, uploads: $0.uploads)
      }
      let saved = Saved(
        logs: logs, phones: state.phones, caregivers: state.caregivers,
        keys: phoneKeys.items.withLock { $0 })
      try JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    var client: MembershipClient {
      MembershipClient(
        currentUser: { Self.local },
        requests: { [self] _ in requests { [weak self] in try await self?.hook($0, $1) } },
        keychain: phoneKeys.keychain,
        transport: { [self] scope, record, nonce in
          let (keys, check) = (phoneKeys, record.keyCheck)
          return EncryptedLogTransport(
            requests: requests { [weak self] in try await self?.syncHook($0, $1) }, scope: scope,
            caregiverID: record.joinID, readNonce: nonce,
            readKey: { try keys.keychain.read(for: scope.logID, check: check) }, check: check,
            ear: { heard in
              try await heard.subscribed()
              try await Task.sleep(for: .seconds(86_400))
            })
        })
    }

    private func requests(_ hook: @escaping Hook) -> EncryptedLogRequests {
      let server = server
      return EncryptedLogRequests(
        accountID: Self.local, url: PretendLogServer.url,
        fetch: { [weak self] request in
          let function = request.url?.lastPathComponent ?? ""
          try await hook(function, false)
          let answer = try await server.fetch(request)
          try await hook(function, true)
          try await self?.save()
          return answer
        })
    }

    private func requests(of account: UUID) -> EncryptedLogRequests {
      let server = server
      return EncryptedLogRequests(
        accountID: account, url: PretendLogServer.url, fetch: { try await server.fetch($0) })
    }

    private func membership(of account: UUID, _ keys: Keys) -> LogMembership {
      LogMembership(requests: requests(of: account), keychain: keys.keychain)
    }

    func start(
      by owner: UUID, _ keys: Keys, name: String, lines: [[String]] = [], on day: Date? = nil
    ) async throws -> LogKey {
      if let day {
        let time = Int64(day.timeIntervalSince1970) * 1_000_000
        server.change { $0.clock = time }
      }
      defer { server.change { $0.clock = nil } }
      let entered = try await membership(of: owner, keys).start(name: name, nonce: UUID())
      for upload in try PackedUploads(lines, with: entered.key).uploads {
        _ = try await requests(of: owner).add(upload, seen: nil, widget: nil, with: entered.key)
      }
      return entered.key.key
    }

    /// A code whose invite works once.
    func code(for key: LogKey) throws -> LogKeyCode {
      let code = UUID().uuidString.lowercased().replacing("-", with: "")
      server.change {
        $0.invites[code] = .init(log: key.logID, expires: $0.now + 600_000_000)
      }
      guard let invite = LogKeyCode.Invite(serverCode: code) else {
        throw MembershipError.unavailable
      }
      return LogKeyCode(key: key, invite: invite)
    }

    func join(_ account: UUID, _ keys: Keys, name: String, _ code: LogKeyCode) async throws {
      _ = try await membership(of: account, keys).join(code, name: name, nonce: UUID())
    }

    func remove(_ account: UUID, from log: UUID) {
      server.change { state in
        state.logs[log]?.members.removeAll { $0.user == account }
        state.phones = state.phones.filter { $0.log != log || $0.user != account }
      }
    }

    /// Ends once the UI test posts this name.
    static func signal(_ name: String) -> AsyncStream<Void> {
      AsyncStream { continuation in
        var token: Int32 = 0
        notify_register_dispatch("com.kivarsha.changelog.\(name)", &token, .main) { _ in
          continuation.yield(())
          continuation.finish()
        }
        let registered = token
        continuation.onTermination = { _ in notify_cancel(registered) }
      }
    }

    static func line(_ event: CareEvent) throws -> String {
      guard let line = String(data: try JSONEncoder().encode(event), encoding: .utf8) else {
        throw JournalError.corrupted
      }
      return line
    }

    static func date(day: Int) throws -> Date {
      let parts = DateComponents(calendar: .current, year: 2026, month: 1, day: day, hour: 12)
      guard let date = parts.date else { throw MembershipError.unavailable }
      return date
    }
  }
#endif
