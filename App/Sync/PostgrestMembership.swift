import Core
import Foundation
import Supabase

extension PostgrestClient {
  func membershipStatus(logID: UUID, practice: Bool) async throws -> MembershipStatus {
    let params: [String: AnyJSON] = [
      "log_id": .string(logID.uuidString), "practice": .bool(practice),
    ]
    return try await rpc("membership_status", params: params).execute().value
  }
}

struct PostgrestMembership: MembershipTransport {
  let database: PostgrestClient
  let caller: UUID
  let practice: Bool

  func membership(logID: UUID) async throws -> MembershipStatus {
    try await database.membershipStatus(logID: logID, practice: practice)
  }

  func leave(logID: UUID, joinID: UUID) async throws {
    guard try await membership(logID: logID) == .active else { throw MembershipError.forbidden }
    let deleted: [PendingCaregiver] = try await database.from("members").delete()
      .eq("log_id", value: logID).eq("user_id", value: caller).eq("role", value: "member")
      .eq("status", value: "active")
      .eq("caregiver_id", value: joinID).select("user_id,display_name,caregiver_id").execute().value
    guard deleted.count == 1 else { throw MembershipError.forbidden }
  }

  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
    try await removeMember(logID: logID, userID: userID, joinID: joinID, pendingOnly: false)
  }

  func removeMember(logID: UUID, userID: UUID, joinID: UUID, pendingOnly: Bool) async throws {
    guard caller != userID, try await membership(logID: logID) == .owner else {
      throw MembershipError.forbidden
    }
    var query = database.from("members").delete().eq("log_id", value: logID)
      .eq("user_id", value: userID).eq("role", value: "member").eq("caregiver_id", value: joinID)
    if pendingOnly { query = query.eq("status", value: "pending") }
    let deleted: [PendingCaregiver] = try await query.select("user_id,display_name,caregiver_id")
      .execute().value
    guard deleted.count == 1 else { throw MembershipError.forbidden }
  }

  func deleteLog(logID: UUID) async throws {
    struct Deleted: Decodable { let id: UUID }
    guard try await membership(logID: logID) == .owner else { throw MembershipError.forbidden }
    let deleted: [Deleted] = try await database.from("logs").delete()
      .eq("id", value: logID).eq("owner_id", value: caller).eq("practice", value: practice)
      .select("id").execute().value
    guard deleted.count == 1 else { throw MembershipError.forbidden }
  }
}
