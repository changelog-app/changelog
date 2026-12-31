import Core
import Foundation
import Security
import Synchronization

/// One made-up phone: the real requests and Keychain code against the pretend server.
final class LogTestPhone {
  enum KeychainFault {
    /// The call does nothing, like before the first unlock.
    case refuse
    /// The app ends before this call, or right after it.
    case endBefore, endAfter
  }

  let account: UUID
  let device: UUID?
  let nonce = UUID()
  let server: PretendLogServer
  /// By place and log ID. Outlives the app.
  private var items: [String: Data] = [:]
  /// By number, counted from 1 since the last launch.
  private var faults: [Int: KeychainFault] = [:]
  private(set) var keychainCalls = 0
  private let ended = Ended()

  private final class Ended: Sendable {
    let value = Mutex(false)
  }

  init(_ server: PretendLogServer, account: UUID = UUID(), device: UUID? = nil) {
    self.server = server
    self.account = account
    self.device = device
  }

  static func requests(
    _ server: PretendLogServer, account: UUID, device: UUID? = nil,
    check: @escaping @Sendable () throws -> Void = {}
  ) -> EncryptedLogRequests {
    EncryptedLogRequests(
      accountID: account, device: device, url: PretendLogServer.url, check: check,
      fetch: { try await server.fetch($0) })
  }

  /// An app that has ended sends nothing.
  var requests: EncryptedLogRequests {
    let ended = ended
    return Self.requests(server, account: account, device: device) {
      if ended.value.withLock(\.self) { throw CancellationError() }
    }
  }

  var membership: LogMembership { LogMembership(requests: requests, keychain: keychain) }

  var keychain: LogKeychain {
    LogKeychain(
      group: "test",
      calls: .init(
        copy: { [self] query in
          call(failed: (errSecInteractionNotAllowed, nil)) {
            items[name(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
          }
        },
        add: { [self] query in
          call(failed: errSecNotAvailable) {
            guard items[name(query)] == nil else { return errSecDuplicateItem }
            return write(query, to: name(query))
          }
        },
        update: { [self] query, change in
          call(failed: errSecNotAvailable) {
            guard items[name(query)] != nil else { return errSecItemNotFound }
            return write(change, to: name(query))
          }
        }), eraseUnfinished: { false })
  }

  func fail(_ call: Int, _ fault: KeychainFault) { faults[call] = fault }

  func relaunch() {
    ended.value.withLock { $0 = false }
    faults = [:]
    keychainCalls = 0
  }

  func key(of logID: UUID, in place: String = "phone") -> Data? {
    items["\(place) \(logID.uuidString.lowercased())"]
  }

  func keep(_ bytes: Data?, for logID: UUID, in place: String = "phone") {
    items["\(place) \(logID.uuidString.lowercased())"] = bytes
  }

  private func call<Result>(failed: Result, _ run: () -> Result) -> Result {
    guard !ended.value.withLock(\.self) else { return failed }
    keychainCalls += 1
    switch faults[keychainCalls] {
    case .refuse: return failed
    case .endBefore:
      ended.value.withLock { $0 = true }
      return failed
    case .endAfter:
      let result = run()
      ended.value.withLock { $0 = true }
      return result
    case nil: return run()
    }
  }

  private func write(_ item: CFDictionary, to name: String) -> OSStatus {
    items[name] = (item as NSDictionary)[kSecValueData] as? Data
    return errSecSuccess
  }

  private func name(_ query: CFDictionary) -> String {
    let query = query as NSDictionary
    let place = query[kSecAttrSynchronizable] as? Bool == true ? "iCloud" : "phone"
    return "\(place) \(query[kSecAttrAccount] as? String ?? "")"
  }
}

extension PretendLogServer {
  /// Unused and good for a day.
  func invite(to log: UUID) -> LogKeyCode.Invite {
    let code = UUID().uuidString.lowercased().replacing("-", with: "")
    change { $0.invites[code] = Invite(log: log, expires: $0.now + 86_400_000_000) }
    return LogKeyCode.Invite(serverCode: code)!
  }

  func remove(_ account: UUID, from log: UUID) {
    change { $0.logs[log]?.members.removeAll { $0.user == account } }
  }

  /// Puts a box into the log as if another phone had sent it.
  @discardableResult
  func store(_ box: Data, id: UUID = UUID(), in log: UUID) -> UUID {
    change { state in
      let time = max(state.now, (state.logs[log]?.uploads.last?.time ?? 0) + 1)
      state.logs[log]?.uploads.append(Upload(id: id, box: box, time: time))
    }
    return id
  }

  /// All requests so far, like `my_logs` or `uploads`.
  var calls: [String] { requests.compactMap { $0.url?.lastPathComponent } }
}
