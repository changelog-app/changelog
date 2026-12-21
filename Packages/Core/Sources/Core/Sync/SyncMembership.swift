import Foundation

public enum MembershipStatus: String, Decodable, Sendable {
  case owner, active, pending
  case none = "removed"
}

/// Endpoints pin the authenticated caller. Authentication or transport failures throw, never `.none`.
public protocol MembershipTransport: Sendable {
  func membership(logID: UUID) async throws -> MembershipStatus
  func leave(logID: UUID, joinID: UUID) async throws
  func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws
  func endSharing(logID: UUID) async throws
  func deleteLog(logID: UUID) async throws
}
