import Core
import Foundation
import Supabase

@MainActor
struct LiveMembershipClient: MembershipClient {
  private let expectedID: UUID?
  private var practice: Bool { !SyncPolicy.realDataEnabled }

  init() { expectedID = nil }
  private init(expectedID: UUID) { self.expectedID = expectedID }

  var userID: UUID? {
    guard let user = SyncClient.shared?.auth.currentUser,
      expectedID == nil || expectedID == user.id,
      user.identities?.contains(where: { $0.userId == user.id && $0.provider == "apple" }) == true
    else { return nil }
    return user.id
  }

  func pinned(to userID: UUID) throws -> any MembershipClient {
    guard self.userID == userID else { throw MembershipError.unavailable }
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
    ["log_id": .string(logID.uuidString), "practice": .bool(practice)]
  }

  func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
    let params: [String: AnyJSON] = [
      "caregiver_id": .string(caregiverID.uuidString), "practice": .bool(practice),
    ]
    return try await request {
      let rows: [RecoveredMembership] =
        try await $0.rpc("membership_for_caregiver", params: params).execute().value
      guard rows.count <= 1 else { throw MembershipError.unavailable }
      return rows.first
    }
  }

  func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
    let params: [String: AnyJSON] = [
      "display_name": try .string(checkedName(displayName)),
      "caregiver_id": .string(caregiverID.uuidString),
      "practice": .bool(practice),
    ]
    return try await request { try await $0.rpc("create_log", params: params).execute().value }
  }

  func createInvite(logID: UUID) async throws -> MembershipInvite {
    try await request { try await $0.rpc("create_invite", params: scope(logID)).execute().value }
  }

  func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID {
    guard MembershipInvite.validCode(code) else { throw MembershipError.invalidInvite }
    let params: [String: AnyJSON] = [
      "code": .string(code), "display_name": try .string(checkedName(displayName)),
      "caregiver_id": .string(caregiverID.uuidString), "practice": .bool(practice),
    ]
    do {
      return try await request { try await $0.rpc("accept_invite", params: params).execute().value }
    } catch let error as PostgrestError where error.code == "22023" {
      throw MembershipError.invalidInvite
    }
  }

  private func status(_ database: PostgrestClient, _ logID: UUID) async throws -> MembershipStatus {
    try await database.rpc("membership_status", params: scope(logID)).execute().value
  }

  func myStatus(logID: UUID) async throws -> MembershipStatus {
    try await request { try await status($0, logID) }
  }

  private func requireOwner(_ database: PostgrestClient, _ logID: UUID) async throws {
    guard try await status(database, logID) == .owner else { throw MembershipError.forbidden }
  }

  func pendingMembers(logID: UUID) async throws -> [PendingCaregiver] {
    try await members(logID: logID, status: "pending")
  }

  func activeMembers(logID: UUID) async throws -> [PendingCaregiver] {
    try await members(logID: logID, status: "active")
  }

  private func members(logID: UUID, status: String) async throws -> [PendingCaregiver] {
    try await request { database in
      try await requireOwner(database, logID)
      return try await database.from("members").select("user_id,display_name,caregiver_id")
        .eq("log_id", value: logID).eq("status", value: status).eq("role", value: "member")
        .order("user_id").execute().value
    }
  }

  func approve(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await request { database in
      try await requireOwner(database, logID)
      try await database.rpc(
        "approve_member", params: ["log_id": logID, "user_id": userID, "join_id": joinID]
      ).execute()
    }
  }

  func decline(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await removeMember(logID: logID, userID: userID, joinID: joinID, pendingOnly: true)
  }

  func remove(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await removeMember(logID: logID, userID: userID, joinID: joinID, pendingOnly: false)
  }

  private func removeMember(
    logID: UUID, userID: UUID, joinID: UUID, pendingOnly: Bool
  ) async throws {
    guard let caller = self.userID, caller != userID else { throw MembershipError.forbidden }
    try await request { database in
      try await requireOwner(database, logID)
      var query = database.from("members").delete().eq("log_id", value: logID)
        .eq("user_id", value: userID).eq("role", value: "member").eq("caregiver_id", value: joinID)
      if pendingOnly { query = query.eq("status", value: "pending") }
      let deleted: [PendingCaregiver] = try await query.select("user_id,display_name,caregiver_id")
        .execute().value
      guard deleted.count == 1 else { throw MembershipError.forbidden }
    }
  }

  func leave(logID: UUID, joinID: UUID) async throws {
    guard let caller = userID else { throw MembershipError.unavailable }
    try await request { database in
      let current = try await status(database, logID)
      guard current == .active || current == .pending else { throw MembershipError.forbidden }
      let deleted: [PendingCaregiver] = try await database.from("members").delete()
        .eq("log_id", value: logID).eq("user_id", value: caller).eq("role", value: "member")
        .eq("caregiver_id", value: joinID).select("user_id,display_name,caregiver_id").execute()
        .value
      guard deleted.count == 1 else { throw MembershipError.forbidden }
    }
  }

  func deleteLog(logID: UUID) async throws {
    struct Deleted: Decodable { let id: UUID }
    guard let caller = userID else { throw MembershipError.unavailable }
    try await request { database in
      try await requireOwner(database, logID)
      let deleted: [Deleted] = try await database.from("logs").delete()
        .eq("id", value: logID).eq("owner_id", value: caller).eq("practice", value: practice)
        .select("id").execute().value
      guard deleted.count == 1 else { throw MembershipError.forbidden }
    }
  }

  func fetchLines(logID: UUID) async throws -> [String] {
    try await request { try await fetchLines(logID: logID, using: $0) }
  }

  func fetchLines(logID: UUID, using database: PostgrestClient) async throws -> [String] {
    struct Row: Decodable {
      let id: UUID
      let line: String
    }
    let initial = try await status(database, logID)
    guard initial == .active || initial == .owner else { throw MembershipError.forbidden }
    var lines = [String]()
    var cursor: UUID?
    while true {
      try Task.checkCancellation()
      var query = database.from("events").select("id,line,logs!inner(practice)")
        .eq("log_id", value: logID).eq("logs.practice", value: practice)
      if let cursor { query = query.gt("id", value: cursor) }
      let rows: [Row] = try await query.order("id").limit(500).execute().value
      guard let last = rows.last else { break }
      lines.append(contentsOf: rows.map(\.line))
      cursor = last.id
    }
    guard try await status(database, logID) == initial else { throw MembershipError.forbidden }
    return lines
  }
}
