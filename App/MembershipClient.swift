import Foundation

struct MembershipInvite: Decodable, Equatable {
  let code: String
  let expiresAt: Date

  enum CodingKeys: String, CodingKey {
    case code
    case expiresAt = "expires_at"
  }

  static func validCode(_ code: String) -> Bool {
    code.utf8.count == 32
      && code.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || $0 == 45 || $0 == 95
      }
  }
}

struct PendingCaregiver: Identifiable, Decodable, Equatable {
  let id: UUID
  let displayName: String
  let joinID: UUID

  enum CodingKeys: String, CodingKey {
    case id = "user_id"
    case displayName = "display_name"
    case joinID = "caregiver_id"
  }
}

enum MembershipStatus: String, Decodable { case owner, active, pending, removed }

struct RecoveredMembership: Equatable, Decodable {
  let logID: UUID
  let joinID: UUID

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case joinID = "join_id"
  }
}

enum MembershipError: Error { case unavailable, invalidName, invalidInvite, forbidden }

@MainActor
protocol MembershipClient {
  // The caregiverID input is the private, account-scoped recovery nonce, never event attribution.
  var userID: UUID? { get }
  func pinned(to userID: UUID) throws -> any MembershipClient
  func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership?
  func createLog(displayName: String, caregiverID: UUID) async throws -> UUID
  func createInvite(logID: UUID) async throws -> MembershipInvite
  func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID
  func pendingMembers(logID: UUID) async throws -> [PendingCaregiver]
  func activeMembers(logID: UUID) async throws -> [PendingCaregiver]
  func approve(logID: UUID, userID: UUID, joinID: UUID) async throws
  func decline(logID: UUID, userID: UUID, joinID: UUID) async throws
  func leave(logID: UUID, joinID: UUID) async throws
  func remove(logID: UUID, userID: UUID, joinID: UUID) async throws
  func deleteLog(logID: UUID) async throws
  func myStatus(logID: UUID) async throws -> MembershipStatus
  func fetchLines(logID: UUID) async throws -> [String]
}

extension MembershipClient {
  func checkedName(_ name: String) throws -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...40).contains(trimmed.unicodeScalars.count) else { throw MembershipError.invalidName }
    return trimmed
  }
}
