import Core
import Foundation

extension CaregiverFlow {
  struct LiveMembership: Equatable, Codable {
    let user: UUID
    let log: UUID
    let join: UUID
  }

  var liveMembership: LiveMembership? {
    guard !SyncPolicy.realDataEnabled, let user = currentUser, disconnectingUser != user,
      eligibleMembership?.user == user
    else { return nil }
    return eligibleMembership
  }

  func practiceJournal(for member: LiveMembership) throws -> Journal {
    guard liveMembership == member else { throw MembershipError.forbidden }
    return try selectedJournal()
  }

  func enableSync(_ scope: Scope, _ record: CaregiverMembershipRecord) {
    eligibleMembership = LiveMembership(user: scope.user, log: record.logID, join: record.joinID)
  }

  // The cache opens the local practice journal offline. Transport independently
  // requires the same active server enrollment before sending any bytes.
  func resumePractice(_ scope: Scope, _ cached: CaregiverMembershipRecord) async throws {
    guard !SyncPolicy.realDataEnabled else { return }
    if cached.wasOwner != true {
      guard cached.completed,
        try await selectedJournal().joinReceipt(logID: cached.logID, joinID: cached.joinID)?
          .completed == true
      else { return }
    }
    try check(scope)
    enableSync(scope, cached)
  }
}
