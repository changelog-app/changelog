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
    guard caller != userID, try await membership(logID: logID) == .owner else {
      throw MembershipError.forbidden
    }
    let deleted: [PendingCaregiver] = try await database.from("members").delete()
      .eq("log_id", value: logID).eq("status", value: "active")
      .eq("user_id", value: userID).eq("role", value: "member").eq("caregiver_id", value: joinID)
      .select("user_id,display_name,caregiver_id").execute().value
    guard deleted.count == 1 else { throw MembershipError.forbidden }
  }

  func endSharing(logID: UUID) async throws {
    let params: [String: AnyJSON] = [
      "log_id": .string(logID.uuidString), "practice": .bool(practice),
    ]
    func end() async throws {
      let _: Date = try await database.rpc("end_sharing", params: params).execute().value
    }
    do {
      try await end()
    } catch let error as URLError where error.code != .cancelled {
      // Only the idempotent RPC can confirm a lost reply. Removed status alone cannot.
      try Task.checkCancellation()
      try await end()
    }
  }

  func deleteLog(logID: UUID) async throws {
    try await deleteLog(logID: logID, endedOnly: false)
  }

  func endedPracticeLogs() async throws -> [EndedPracticeLog] {
    guard practice == !SyncPolicy.realDataEnabled else { throw MembershipError.forbidden }
    return try await database.from("logs").select("id,ended_at")
      .eq("owner_id", value: caller).eq("practice", value: practice)
      .not("ended_at", operator: .is, value: "null")
      .order("ended_at", ascending: false).execute().value
  }

  func deleteEndedPracticeLog(logID: UUID) async throws {
    guard practice == !SyncPolicy.realDataEnabled else { throw MembershipError.forbidden }
    try await deleteLog(logID: logID, endedOnly: true)
  }

  private func deleteLog(logID: UUID, endedOnly: Bool) async throws {
    struct Deleted: Decodable { let id: UUID }
    let query = database.from("logs").delete()
      .eq("id", value: logID).eq("owner_id", value: caller).eq("practice", value: practice)
    if endedOnly { _ = query.not("ended_at", operator: .is, value: "null") }
    let deleted: [Deleted] = try await query.select("id").execute().value
    guard deleted.map(\.id) == [logID] else { throw MembershipError.forbidden }
  }
}
