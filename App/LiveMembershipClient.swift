import Core
import Foundation
import Supabase

@MainActor
struct LiveMembershipClient: MembershipClient {
  private let expectedID: UUID?

  init() { expectedID = nil }
  private init(expectedID: UUID) { self.expectedID = expectedID }

  #if DEBUG
    private var stub: (user: UUID, database: PostgrestClient)?

    init(user: UUID, database: PostgrestClient) {
      expectedID = user
      stub = (user, database)
    }
  #endif

  var userID: UUID? {
    #if DEBUG
      if let stub { return stub.user }
    #endif
    guard !PhoneErase.blocked, let user = SyncClient.shared?.auth.currentUser,
      expectedID == nil || expectedID == user.id,
      user.identities?.contains(where: { $0.userId == user.id && $0.provider == "apple" }) == true
    else { return nil }
    return user.id
  }

  func pinned(to userID: UUID) throws -> any MembershipClient {
    guard self.userID == userID else { throw MembershipError.unavailable }
    #if DEBUG
      if stub != nil { return self }
    #endif
    return LiveMembershipClient(expectedID: userID)
  }

  private static let transport: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return URLSession(configuration: configuration)
  }()

  // Keep the same JWT across every page and role check, even during account changes.
  private func request<T>(
    _ operation: @MainActor (PostgrestClient) async throws -> T
  ) async throws -> T {
    #if DEBUG
      if let stub { return try await operation(stub.database) }
    #endif
    guard let caller = userID, let client = SyncClient.shared,
      case .configured(let url, let key) = SyncConfig.current
    else { throw MembershipError.unavailable }
    let session = try await client.auth.session
    guard userID == caller, session.user.id == caller else { throw MembershipError.unavailable }
    let transport = Self.transport
    let database = PostgrestClient(
      url: url.appending(path: "rest/v1"), headers: ["apikey": key], logger: nil,
      fetch: { try await transport.data(for: $0) }
    ).setAuth(session.accessToken)
    let value = try await operation(database)
    guard userID == caller else { throw MembershipError.unavailable }
    return value
  }

  private func scope(_ logID: UUID) -> [String: AnyJSON] {
    ["log_id": .string(logID.uuidString), "practice": false]
  }

  func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
    let params: [String: AnyJSON] = [
      "caregiver_id": .string(caregiverID.uuidString), "practice": false,
    ]
    return try await request {
      let rows: [RecoveredMembership] =
        try await $0.rpc("membership_for_caregiver", params: params).execute().value
      guard rows.count <= 1 else { throw MembershipError.unavailable }
      return rows.first
    }
  }

  func accountLogs() async throws -> AccountLogs {
    try await request {
      let reply = try await $0.rpc("account_logs", params: ["practice": false]).execute()
      return try Self.decodeAccountLogs(reply.data)
    }
  }

  static func decodeAccountLogs(_ data: Data) throws -> AccountLogs {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return try decoder.decode(AccountLogs.self, from: data)
  }

  func returnToLog(logID: UUID, caregiverID: UUID) async throws -> UUID {
    var params = scope(logID)
    params["device_nonce"] = .string(caregiverID.uuidString)
    do {
      return try await request { try await $0.rpc("return_to_log", params: params).execute().value }
    } catch let error as PostgrestError where error.code == "22023" {
      throw MembershipError.forbidden
    }
  }

  func membersOnSeveralDevices(logID: UUID) async throws -> Set<UUID> {
    try await request {
      try await $0.rpc("members_on_several_devices", params: scope(logID)).execute().value
    }
  }

  func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
    let params: [String: AnyJSON] = [
      "display_name": try .string(checkedName(displayName)),
      "caregiver_id": .string(caregiverID.uuidString),
      "practice": false,
    ]
    return try await request { try await $0.rpc("create_log", params: params).execute().value }
  }

  func createInvite(logID: UUID) async throws -> MembershipInvite {
    try await request { try await $0.rpc("create_invite", params: scope(logID)).execute().value }
  }

  func inviteMemberName(code: String) async throws -> String? {
    let params: [String: AnyJSON] = ["code": .string(code), "practice": false]
    return try await request {
      try await $0.rpc("invite_member_name", params: params).execute().value
    }
  }

  func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID {
    guard MembershipInvite.validCode(code) else { throw MembershipError.invalidInvite }
    let params: [String: AnyJSON] = [
      "code": .string(code),
      "display_name": .string(displayName.trimmingCharacters(in: .whitespacesAndNewlines)),
      "caregiver_id": .string(caregiverID.uuidString), "practice": false,
    ]
    do {
      return try await request { try await $0.rpc("accept_invite", params: params).execute().value }
    } catch let error as PostgrestError where error.code == "22023" {
      throw MembershipError.invalidInvite
    } catch let error as PostgrestError where error.code == "22004" {
      throw MembershipError.invalidName
    }
  }

  private func endpoint(_ database: PostgrestClient) throws -> PostgrestMembership {
    guard let caller = userID else { throw MembershipError.unavailable }
    return PostgrestMembership(database: database, caller: caller)
  }

  private func status(_ database: PostgrestClient, _ logID: UUID) async throws -> MembershipStatus {
    try await database.membershipStatus(logID: logID)
  }

  func membership(logID: UUID) async throws -> MembershipStatus {
    try await request { try await status($0, logID) }
  }

  func roster(logID: UUID) async throws -> [RosterEntry] {
    try await request { database in
      guard let caller = userID else { throw MembershipError.unavailable }
      let initial = try await status(database, logID)
      guard initial == .active || initial == .owner else { throw MembershipError.forbidden }
      let rows: [RosterRow]
      do {
        rows = try await database.rpc("log_roster", params: scope(logID)).execute().value
      } catch let error as PostgrestError where error.code == "42501" {
        throw MembershipError.forbidden
      }
      guard try await status(database, logID) == initial else { throw MembershipError.forbidden }
      return rows.map {
        RosterEntry(
          id: $0.id, displayName: $0.displayName, role: $0.role, isSelf: $0.id == caller,
          joinID: $0.joinID, removable: initial == .owner)
      }
    }
  }

  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await request {
      try await endpoint($0).removeMember(logID: logID, userID: userID, joinID: joinID)
    }
  }

  func leave(logID: UUID, joinID: UUID) async throws {
    try await request { try await endpoint($0).leave(logID: logID, joinID: joinID) }
  }

  func endSharing(logID: UUID) async throws {
    try await request { try await endpoint($0).endSharing(logID: logID) }
  }

  func deleteLog(logID: UUID) async throws {
    try await request { try await endpoint($0).deleteLog(logID: logID) }
  }

  func leftoverLogs() async throws -> [LeftoverLog] {
    try await request { try await endpoint($0).leftoverLogs() }
  }

  func deleteLeftoverLog(logID: UUID) async throws {
    try await request { try await endpoint($0).deleteLeftoverLog(logID: logID) }
  }

  func birthDetails(logID: UUID) async throws -> BirthDetailsRow {
    try await request { database in
      let status = try await status(database, logID)
      guard status == .active || status == .owner else { throw MembershipError.forbidden }
      return try await database.birthDetails(in: logID)
    }
  }

  func fetchLines(logID: UUID) async throws -> [String] {
    try await request { try await fetchLines(logID: logID, using: $0) }
  }

  func fetchLines(logID: UUID, using database: PostgrestClient) async throws -> [String] {
    let initial = try await status(database, logID)
    guard initial == .active || initial == .owner else { throw MembershipError.forbidden }
    let lines = try await database.events(in: logID, after: nil).map(\.line)
    guard try await status(database, logID) == initial else { throw MembershipError.forbidden }
    return lines
  }
}

private struct RosterRow: Decodable {
  let id: UUID
  let displayName: String
  let role: RosterEntry.Role
  let joinID: UUID?

  enum CodingKeys: String, CodingKey {
    case id = "user_id"
    case displayName = "display_name"
    case role
    case joinID = "join_id"
  }
}
