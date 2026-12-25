import Core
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

struct RosterEntry: Identifiable, Equatable {
  enum Role: String, Decodable { case owner, partner }

  let id: UUID
  let displayName: String
  let role: Role
  let isSelf: Bool
  let joinID: UUID?
  /// Only the owner's phone offers Remove.
  var removable = false

  var removalTarget: PendingCaregiver? {
    guard removable, role == .partner, !isSelf, let joinID else { return nil }
    return PendingCaregiver(id: id, displayName: displayName, joinID: joinID)
  }
}

struct RecoveredMembership: Equatable, Decodable {
  let logID: UUID
  let joinID: UUID

  enum CodingKeys: String, CodingKey {
    case logID = "log_id"
    case joinID = "join_id"
  }
}

enum MembershipError: Error { case unavailable, invalidName, invalidInvite, forbidden }

/// A log its owner can only delete: sharing ended, or it's from practice sharing, which is gone.
struct LeftoverLog: Decodable, Equatable, Identifiable {
  let id: UUID
  let practice: Bool
  let endedAt: Date?

  enum CodingKeys: String, CodingKey {
    case id, practice
    case endedAt = "ended_at"
  }
}

@MainActor
protocol MembershipClient: MembershipTransport {
  // The caregiverID input is the private, account-scoped recovery nonce, never event attribution.
  var userID: UUID? { get }
  func pinned(to userID: UUID) throws -> any MembershipClient
  func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership?
  func createLog(displayName: String, caregiverID: UUID) async throws -> UUID
  func createInvite(logID: UUID) async throws -> MembershipInvite
  func inviteMemberName(code: String) async throws -> String?
  func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID
  func roster(logID: UUID) async throws -> [RosterEntry]
  func leftoverLogs() async throws -> [LeftoverLog]
  func deleteLeftoverLog(logID: UUID) async throws
  func fetchLines(logID: UUID) async throws -> [String]
}

extension MembershipClient {
  func checkedName(_ name: String) throws -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...40).contains(trimmed.unicodeScalars.count) else { throw MembershipError.invalidName }
    return trimmed
  }
}
