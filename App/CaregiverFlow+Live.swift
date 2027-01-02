import Core
import Foundation

extension CaregiverFlow {
  struct LiveMembership: Equatable, Codable {
    let user: UUID
    let log: UUID
    let join: UUID
    // Bindings written before real sync were always practice. They never equal a new one.
    private var real: Bool?

    init(user: UUID, log: UUID, join: UUID) {
      self.user = user
      self.log = log
      self.join = join
      real = true
    }

    var scope: SyncScope { SyncScope(accountID: user, logID: log) }
    var enrollment: Enrollment { Enrollment(log: log, join: join) }
  }

  /// An account can keep its caregiver ID across logs, so the log counts too.
  struct Enrollment: Hashable {
    let log: UUID
    let join: UUID
  }

  var enrollment: Enrollment? { record.map { Enrollment(log: $0.logID, join: $0.joinID) } }

  var liveMembership: LiveMembership? {
    guard let user = currentUser, disconnectingUser != user,
      eligibleMembership?.user == user, eligibleMembership != endedMembership
    else { return nil }
    return eligibleMembership
  }

  func practiceJournal(for member: LiveMembership) throws -> Journal {
    guard liveMembership == member else { throw MembershipError.forbidden }
    return selectedJournal()
  }

  func transport(for log: SyncScope) -> EncryptedLogTransport? {
    guard let scope = try? scope(), let record = try? scope.file.read(), record.logID == log.logID
    else { return nil }
    let (journal, recoveryKey, project) = (selectedJournal(), recoveryKey, project)
    return try? scope.client.makeTransport(log, record) {
      guard let marker = try await journal.sharingCaregiverID() else {
        throw SyncFailure.unavailable
      }
      return recoveryKey(marker, log.accountID, project)
    }
  }

  /// Who signs an entry saved before sharing is back after a launch. Unsigned, it would look like
  /// one from an older version.
  var savedAuthor: UUID? {
    guard let cached = try? scope().file.read(), cached.completed else { return nil }
    return cached.joinID
  }

  func binding(_ scope: Scope, _ record: CaregiverMembershipRecord) -> LiveMembership {
    LiveMembership(user: scope.user, log: record.logID, join: record.joinID)
  }

  func enableSync(_ scope: Scope, _ record: CaregiverMembershipRecord) {
    eligibleMembership = binding(scope, record)
  }

  func needsEndCleanup(_ scope: Scope) throws -> Bool {
    if try scope.file.hasEnded() { return true }
    guard let endedMembership, endedMembership.user == scope.user,
      let cached = try scope.file.read()
    else { return false }
    return binding(scope, cached) == endedMembership
  }

  func finishEndedMembership(_ member: LiveMembership) async {
    guard member == liveMembership else { return }
    // Hide the ended enrollment even if another operation must finish before cleanup.
    eligibleMembership = nil
    endedMembership = member
    roster = nil
    invite = nil
    keyCode = nil
    if busy {
      await refresh()
      return
    }
    await run("Couldn’t finish ending sharing. Refresh to try again.", as: .endSharing) {
      let scope = try self.scope()
      guard member.user == scope.user, let record = try scope.file.read(),
        record.logID == member.log, record.joinID == member.join
      else { throw MembershipError.forbidden }
      try await self.endSharing(scope, record)
    }
  }

  // The cache opens the selected journal offline. Transport independently
  // requires the same active server enrollment before sending any bytes.
  func resumeMembership(_ scope: Scope, _ cached: CaregiverMembershipRecord) async throws {
    let start = revision
    guard disconnectingUser != scope.user,
      binding(scope, cached) != endedMembership
    else { return }
    let journal = selectedJournal()
    // What an older version saved in between was never meant for the log.
    try await journal.stopAfterOlderBuild()
    guard cached.completed,
      try await journal.joinAnswer(
        joinID: cached.joinID, scope: binding(scope, cached).scope)?.completed == true
    else { return }
    try check(scope)
    guard start == revision, disconnectingUser != scope.user, try !scope.file.hasEnded() else {
      return
    }
    enableSync(scope, cached)
  }

  func showActive(_ scope: Scope, _ value: CaregiverMembershipRecord) async throws {
    let receipt = try await selectedJournal().joinAnswer(
      joinID: value.joinID, scope: binding(scope, value).scope)
    try check(scope)
    guard let receipt, receipt.completed else { throw MembershipError.unavailable }
    record = value
    enableSync(scope, value)
    scope.client.keychain.repairICloud(for: value.logID, check: value.keyCheck)
    page = isOwner ? .owner : .joined(conflicts: receipt.conflictCount)
  }
}
