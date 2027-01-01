import Core
import Foundation
import Security
import Synchronization

/// One made-up phone: the real requests and Keychain code against the pretend server.
final class LogTestPhone: Sendable {
  enum KeychainFault: Sendable {
    /// The call does nothing, like before the first unlock.
    case refuse
    /// The app ends before this call, or right after it.
    case endBefore, endAfter
  }

  let account: UUID
  let device: UUID?
  let nonce = UUID()
  let server: PretendLogServer
  private let state = Mutex(State())
  private let ended = Ended()

  private struct State {
    /// By place and log ID. Outlives the app.
    var items: [String: Data] = [:]
    /// By number, counted from 1 since the last launch.
    var faults: [Int: KeychainFault] = [:]
    var calls = 0
    var locked = false
  }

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

  var keychainCalls: Int { state.withLock(\.calls) }
  var membership: LogMembership { LogMembership(requests: requests, keychain: keychain) }

  var keychain: LogKeychain {
    LogKeychain(
      group: "test",
      calls: .init(
        copy: { [self] query in
          call(failed: (errSecInteractionNotAllowed, nil)) { items in
            items[name(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
          }
        },
        add: { [self] query in
          call(failed: errSecNotAvailable) { items in
            guard items[name(query)] == nil else { return errSecDuplicateItem }
            items[name(query)] = bytes(query)
            return errSecSuccess
          }
        },
        update: { [self] query, change in
          call(failed: errSecNotAvailable) { items in
            guard items[name(query)] != nil else { return errSecItemNotFound }
            items[name(query)] = bytes(change)
            return errSecSuccess
          }
        }), eraseUnfinished: { false })
  }

  func fail(_ call: Int, _ fault: KeychainFault) {
    state.withLock { $0.faults[call] = fault }
  }

  /// Nothing in the Keychain can be read or written, as before the first unlock.
  func lock(_ locked: Bool = true) { state.withLock { $0.locked = locked } }

  func end() { ended.value.withLock { $0 = true } }

  func checkRunning() throws {
    if ended.value.withLock(\.self) { throw CancellationError() }
  }

  func relaunch() {
    ended.value.withLock { $0 = false }
    state.withLock { ($0.faults, $0.calls) = ([:], 0) }
  }

  func key(of logID: UUID, in place: String = "phone") -> Data? {
    state.withLock { $0.items["\(place) \(logID.uuidString.lowercased())"] }
  }

  func keep(_ bytes: Data?, for logID: UUID, in place: String = "phone") {
    state.withLock { $0.items["\(place) \(logID.uuidString.lowercased())"] = bytes }
  }

  private func call<Result>(
    failed: Result, _ run: (inout [String: Data]) -> Result
  ) -> Result {
    guard !ended.value.withLock(\.self) else { return failed }
    let fault = state.withLock { state in
      state.calls += 1
      return state.faults[state.calls]
    }
    if case .refuse = fault { return failed }
    if state.withLock(\.locked) { return failed }
    if case .endBefore = fault {
      ended.value.withLock { $0 = true }
      return failed
    }
    let result = withItems(run)
    if case .endAfter = fault { ended.value.withLock { $0 = true } }
    return result
  }

  /// The Keychain's types can't cross a lock, so its items are taken out and put back.
  private func withItems<Result>(_ run: (inout [String: Data]) -> Result) -> Result {
    var items = state.withLock(\.items)
    let old = items
    let result = run(&items)
    let changed = items
    if changed != old { state.withLock { $0.items = changed } }
    return result
  }

  private func bytes(_ item: CFDictionary) -> Data? {
    (item as NSDictionary)[kSecValueData] as? Data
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
    change {
      $0.logs[log]?.members.removeAll { $0.user == account }
      $0.phones = $0.phones.filter { $0.log != log || $0.user != account }
    }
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
