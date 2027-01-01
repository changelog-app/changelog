import Core
import Foundation

/// A one-time invite: from the server as its bare code, and on screen as the text of the QR code.
struct MembershipInvite: Decodable, Equatable {
  let code: String
  let expiresAt: Date

  enum CodingKeys: String, CodingKey {
    case code
    case expiresAt = "expires_at"
  }

  init(code: String, expiresAt: Date) {
    self.code = code
    self.expiresAt = expiresAt
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    code = try values.decode(String.self, forKey: .code)
    let text = try values.decode(String.self, forKey: .expiresAt)
    expiresAt = try Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains("."))
      .parse(text)
  }

  /// An invite from before logs had keys.
  static func validCode(_ code: String) -> Bool {
    code.utf8.count == 32
      && code.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || $0 == 45 || $0 == 95
      }
  }
}

struct PendingCaregiver: Identifiable, Equatable {
  let id: UUID
  let displayName: String
  let joinID: UUID
}

struct RosterEntry: Identifiable, Equatable {
  enum Role: String { case owner, partner }

  let id: UUID
  let displayName: String
  let role: Role
  let isSelf: Bool
  let joinID: UUID
  /// Only the owner's phone offers Remove.
  var removable = false

  var removalTarget: PendingCaregiver? {
    guard removable, role == .partner, !isSelf else { return nil }
    return PendingCaregiver(id: id, displayName: displayName, joinID: joinID)
  }
}

/// A log this account can use on this phone without a code.
struct AccountLog: Equatable, Identifiable {
  let log: EncryptedLog
  /// The other caregivers' names, the owner's first. Empty without the key.
  let others: [String]
  /// Without the key nothing in the log can be read.
  let key: KeyState

  var id: UUID { log.logID }
  var keyCheck: Data { log.keyCheck }
  var startedAt: Date { log.startedAt }
  var hasKey: Bool { key == .here }
}

/// A log's key, as this phone's Keychain shows it now.
enum KeyState {
  case here, missing
  /// Not now, like before the first unlock. Says nothing about whether there is a key.
  case unreadable
}

enum MembershipError: Error { case unavailable, invalidName, invalidInvite, forbidden }

/// What the sharing pages ask about encrypted logs, for the account signed in now.
@MainActor
struct MembershipClient {
  static let unknownName = "Unknown caregiver"

  let currentUser: () -> UUID?
  let makeRequests: (UUID) throws -> EncryptedLogRequests
  let keychain: LogKeychain
  typealias ReadNonce = @Sendable () async throws -> UUID
  typealias MakeTransport = (
    SyncScope, CaregiverMembershipRecord, @escaping ReadNonce
  ) throws -> EncryptedLogTransport?
  let makeTransport: MakeTransport
  private var pinnedUser: UUID?

  init(
    currentUser: @escaping () -> UUID?,
    requests: @escaping (UUID) throws -> EncryptedLogRequests, keychain: LogKeychain,
    transport: @escaping MakeTransport
  ) {
    self.currentUser = currentUser
    makeRequests = requests
    self.keychain = keychain
    makeTransport = transport
  }

  var userID: UUID? {
    let user = currentUser()
    return pinnedUser == nil || pinnedUser == user ? user : nil
  }

  func pinned(to user: UUID) throws -> Self {
    guard userID == user else { throw MembershipError.unavailable }
    var client = self
    client.pinnedUser = user
    return client
  }

  private func requests() throws -> EncryptedLogRequests {
    guard let userID else { throw MembershipError.unavailable }
    return try makeRequests(userID)
  }

  /// `.forbidden` only if the server refused this log to this account.
  private func ask<Answer>(
    _ request: (EncryptedLogRequests) async throws -> Answer
  ) async throws -> Answer {
    do {
      return try await request(requests())
    } catch LogRequestFailure.notInLog {
      throw MembershipError.forbidden
    } catch LogRequestFailure.invalidInvite {
      throw MembershipError.invalidInvite
    }
  }

  func membership() throws -> LogMembership {
    LogMembership(requests: try requests(), keychain: keychain)
  }

  // MARK: The key

  func key(of logID: UUID, check: Data) throws -> CheckedLogKey {
    try CheckedLogKey(
      keychain.read(for: logID, check: check), logID: logID, check: check)
  }

  /// Asks only the Keychain. Nothing is sent.
  func keyState(of logID: UUID, check: Data) -> KeyState {
    do {
      _ = try keychain.read(for: logID, check: check)
      return .here
    } catch { return error == .notReadable ? .unreadable : .missing }
  }

  // MARK: Logs

  /// Throws unless the server knows encrypted logs.
  func checkServer() async throws { _ = try await ask { try await $0.myLogs() } }

  /// This phone's own registration.
  func recoverLog(nonce: UUID) async throws -> EncryptedLog? {
    try await ask { try await $0.myLog(nonce: nonce) }
  }

  func accountLogs() async throws -> [AccountLog] {
    try await ask { try await $0.myLogs() }.map(seen)
  }

  /// The log with what this phone's Keychain holds for it now. Nothing is sent.
  func seen(_ log: EncryptedLog) -> AccountLog {
    guard let key = try? key(of: log.logID, check: log.keyCheck) else {
      return AccountLog(log: log, others: [], key: keyState(of: log.logID, check: log.keyCheck))
    }
    return AccountLog(log: log, others: log.others.map { $0.name(with: key).shown }, key: .here)
  }

  func status(of logID: UUID) async throws -> MembershipStatus {
    MembershipStatus(try await ask { try await $0.status(of: logID) })
  }

  func returnToLog(_ logID: UUID, nonce: UUID) async throws -> UUID {
    try await ask { try await $0.returnToLog(logID, nonce: nonce) }
  }

  func arrived(in logID: UUID, check: Data) async throws -> ArrivedUploads {
    let key = try key(of: logID, check: check)
    return try await ask { try await $0.uploads(after: nil, with: key) }
  }

  // MARK: People

  func roster(of logID: UUID, check: Data) async throws -> [RosterEntry] {
    guard let caller = userID else { throw MembershipError.unavailable }
    let people = try await ask { try await $0.people(in: logID) }
    let key = try? key(of: logID, check: check)
    let owns = people.contains { $0.userID == caller && $0.role == .owner }
    return people.map { person in
      RosterEntry(
        id: person.userID, displayName: key.map { person.name(with: $0).shown } ?? Self.unknownName,
        role: person.role == .owner ? .owner : .partner, isSelf: person.userID == caller,
        joinID: person.caregiverID, removable: owns)
    }
  }

  func membersOnSeveralDevices(_ logID: UUID) async throws -> Set<UUID> {
    try await ask { try await $0.membersOnSeveralDevices(logID) }
  }

  func createInvite(for logID: UUID, check: Data) async throws -> MembershipInvite {
    let key = try key(of: logID, check: check)
    let invite = try await ask { try await $0.createInvite(for: logID) }
    guard let code = LogKeyCode.Invite(serverCode: invite.code) else {
      throw LogRequestFailure.invalidAnswer
    }
    return MembershipInvite(
      code: LogKeyCode(key: key.key, invite: code).text, expiresAt: invite.expiresAt)
  }

  func look(at invite: LogKeyCode.Invite) async throws -> LogInvite {
    try await ask { try await $0.look(at: invite) }
  }

  func remove(_ user: UUID, joinID: UUID, from logID: UUID) async throws {
    try await ask { try await $0.removeMember(user, caregiver: joinID, from: logID) }
  }
}

extension LogName {
  @MainActor fileprivate var shown: String {
    switch self {
    case .known(let name): name
    case .unknown: MembershipClient.unknownName
    }
  }
}
