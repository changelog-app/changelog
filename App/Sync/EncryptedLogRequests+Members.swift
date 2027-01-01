import Core
import Foundation
import Supabase

private struct RemovedMember: Decodable, Equatable {
  let userID: UUID
  let caregiverID: UUID
}

extension RemovedMember {
  private enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case caregiverID = "caregiver_id"
  }
}

/// Who is in a log and on which phones.
extension EncryptedLogRequests {
  func createInvite(for logID: UUID) async throws -> MembershipInvite {
    try await call("create_invite", ["log_id": logID.json, "practice": false])
  }

  /// Registers this phone for a log its account is in.
  /// - Returns: The account's caregiver ID there.
  func returnToLog(_ logID: UUID, nonce: UUID) async throws -> UUID {
    do {
      return try await call(
        "return_to_log",
        ["log_id": logID.json, "practice": false, "device_nonce": nonce.json])
    } catch LogRequestFailure.invalidInvite {
      // The same code as for an invite. Here it only means that this account isn't in the log.
      throw LogRequestFailure.notInLog
    }
  }

  /// Accounts that use this log on more than one device. A best guess by push token.
  func membersOnSeveralDevices(_ logID: UUID) async throws -> Set<UUID> {
    try await call("members_on_several_devices", ["log_id": logID.json, "practice": false])
  }

  /// Leaves the log, or removes someone else from the caller's own. The server allows nothing more.
  /// - Parameter caregiver: Someone removed and added again has another one.
  func removeMember(_ user: UUID, caregiver: UUID, from logID: UUID) async throws {
    let removed: [RemovedMember] = try await send {
      try $0.from("members").delete().eq("log_id", value: logID).eq("status", value: "active")
        .eq("user_id", value: user).eq("role", value: "member")
        .eq("caregiver_id", value: caregiver).select("user_id,caregiver_id")
    }
    guard removed == [RemovedMember(userID: user, caregiverID: caregiver)] else {
      throw LogRequestFailure.notInLog
    }
  }
}

extension SyncFailure {
  /// - Parameter error: From a request about an encrypted log, or anything `classify` knows.
  static func reason(_ error: any Error) -> Self {
    switch error {
    case let failure as LogRequestFailure: Self(failure)
    case LogMembership.Failure.request(let failure): Self(failure)
    case LogMembership.Failure.keyMissing, LogKeychain.Failure.missing, LogKeychain.Failure.wrong:
      .keyMissing
    case LogMembership.Failure.keyNotReadable, LogKeychain.Failure.notReadable: .keyNotReadable
    default: classify(error)
    }
  }

  private init(_ failure: LogRequestFailure) {
    self =
      switch failure {
      case .offline: .offline
      case .unavailable: .unavailable
      case .limitReached: .limitReached
      case .signedOut, .otherAccount: .authentication
      case .notInLog: .unauthorized
      case .wrongKey: .keyMissing
      case .invalidInvite, .alreadyUsed, .refusedValue, .missingValue, .unknown, .invalidAnswer,
        .otherLog, .invalidName, .tooLong:
        .invalidResponse
      }
  }
}

extension MembershipStatus {
  init(_ status: LogStatus) {
    self =
      switch status {
      case .owner: .owner
      case .active: .active
      case .removed: .none
      }
  }
}
