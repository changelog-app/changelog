import Core
import Foundation

extension CaregiverFlow {
  struct Scope {
    let user: UUID
    let client: MembershipClient
    let file: CaregiverMembershipFile
  }

  func signIn() async {
    await run("Couldn’t sign in. Try again.", as: .signIn) { try await self.account.signIn() }
    if currentUser != nil { await refresh() }
  }

  func makeInvite() async {
    await run("Couldn’t create an invite. Try again.", as: .makeInvite) {
      let scope = try self.scope()
      guard case .owner = self.page, let record = self.record else {
        throw MembershipError.forbidden
      }
      let invite = try await scope.client.createInvite(for: record.logID, check: record.keyCheck)
      try self.check(scope)
      self.keyCode = nil
      self.invite = invite
    }
  }

  enum Exit {
    case leave, end
    case remove(PendingCaregiver)
  }

  func check(_ scope: Scope) throws {
    try Task.checkCancellation()
    guard scope.user == currentUser, scope.user == scope.client.userID else {
      throw MembershipError.forbidden
    }
  }

  func choose(_ choice: JoinChoice) async {
    guard let pendingReturn else { return }
    await chooseAfterReturn(choice, pendingReturn)
  }
}

extension CaregiverFlow {
  func verifyEnded(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.status(of: old.logID)
    try check(scope)
    if status == .none { return }
    guard status == .active || status == .owner else { throw MembershipError.unavailable }
    let active = try await scope.client.roster(of: old.logID, check: old.keyCheck)
    guard let join = active.first(where: { $0.id == scope.user })?.joinID, join != old.joinID
    else { throw MembershipError.unavailable }
  }

  func confirm(_ action: Exit, enrollment: Enrollment) async {
    await run("Couldn’t update sharing. Refresh to check it.") {
      let scope = try self.scope()
      guard let record = self.record, self.enrollment == enrollment,
        self.binding(scope, record) != self.endedMembership, self.disconnectingUser != scope.user
      else {
        throw MembershipError.forbidden
      }
      // An RPC can commit before its reply is lost. Only recovery determines the outcome.
      switch (action, self.page) {
      case (.leave, .choice), (.leave, .joined):
        guard !self.isOwner else { throw MembershipError.forbidden }
        try? await scope.client.remove(scope.user, joinID: record.joinID, from: record.logID)
      case (.end, .owner) where self.isOwner:
        do {
          _ = try await scope.client.membership().end(record.logID) {
            try await self.loadBeforeEnd(scope, record)
          }
        } catch LogMembership.Failure.catchUpFailed {
          throw LogMembership.Failure.catchUpFailed
        } catch { Report.problem(.endSharing, error) }
      case (.remove(let target), .owner)
      where self.roster?.contains(where: { $0.removalTarget == target }) == true:
        try? await scope.client.remove(target.id, joinID: target.joinID, from: record.logID)
      default: throw MembershipError.forbidden
      }
      try self.check(scope)
      do {
        try await self.restoreAfterExit(scope)
      } catch {
        try self.check(scope)
        self.membershipFailure = .check(SyncFailure.reason(error))
        throw error
      }
      guard self.enrollment == enrollment else { return }
      if case .remove(let target) = action {
        guard self.isOwner, let roster = self.roster else { throw MembershipError.unavailable }
        if roster.contains(where: { $0.joinID == target.joinID }) {
          self.message = "This caregiver still has access. Try again."
        } else {
          self.message = Self.removedMessage(target.displayName)
        }
      } else {
        self.message = "Sharing is still on. Try again."
      }
    }
  }

  static func removedMessage(_ name: String) -> String {
    "\(name) keeps what’s already on their iPhones and gets nothing new. "
      + "For a new key, end sharing and share again."
  }

  /// Before this phone's own answer there is nothing it could load. Without the key it must not
  /// delete what it can't read.
  private func loadBeforeEnd(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    guard record.completed else { return }
    _ = try scope.client.key(of: record.logID, check: record.keyCheck)
    guard let catchUp else { throw MembershipError.unavailable }
    try await catchUp()
  }

  func endSharing(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    roster = nil
    invite = nil
    keyCode = nil
    eligibleMembership = nil
    endedMembership = binding(scope, old)
    // A cold push must not restore this enrollment while teardown is suspended.
    let marked = Result { try scope.file.markEnded() }
    await stopSync()
    try check(scope)
    page = .opening
    try marked.get()
    try await selectedJournal().clearSyncState(binding(scope, old).scope)
    try check(scope)
    if try scope.file.read() != nil { try scope.file.clear() }
    reset()
    recordedUser = scope.user
    sharingEnded = true
    page = .ended
  }

  func showStatus(
    _ scope: Scope, _ record: CaregiverMembershipRecord, checkingExit: Bool
  ) async throws {
    let status = try await scope.client.status(of: record.logID)
    try check(scope)
    membershipFailure = nil
    isOwner = status == .owner
    switch status {
    case .pending: throw MembershipError.unavailable
    case .active, .owner: try await showActive(scope, record)
    case .none:
      try await endSharing(scope, record)
      return
    }
    try await refreshRoster(scope, record, checkingExit: checkingExit)
  }

  func refreshRoster(
    _ scope: Scope, _ old: CaregiverMembershipRecord, checkingExit: Bool = false
  ) async throws {
    let start = revision
    let active: [RosterEntry]
    do {
      active = try await scope.client.roster(of: old.logID, check: old.keyCheck)
    } catch {
      try check(scope)
      if checkingExit { throw error }
      guard revision == start, record == old, endedMembership != binding(scope, old) else { return }
      if eligibleMembership != nil, SyncFailure.reason(error) == .offline {
        membershipFailure = .offlineRoster
        return
      }
      roster = nil
      if case MembershipError.forbidden = error { try await endFromRoster(scope, old) }
      return
    }
    try check(scope)
    guard revision == start, record == old, endedMembership != binding(scope, old) else { return }
    membershipFailure = nil
    let ownJoin = active.first(where: { $0.id == scope.user })?.joinID
    if checkingExit {
      guard ownJoin == old.joinID else {
        throw MembershipError.unavailable
      }
    }
    guard let join = ownJoin else {
      roster = nil
      invite = nil
      keyCode = nil
      eligibleMembership = nil
      page = .opening
      return
    }
    guard join == old.joinID else {
      try await endFromRoster(scope, old)
      return
    }
    if active.contains(where: { !$0.isSelf && roster?.contains($0) != true }) { invite = nil }
    roster = active
    await findSeveralDevices(scope, old)
  }

  private func endFromRoster(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    if busy {
      try await endSharing(scope, old)
    } else {
      await run("Couldn’t finish ending sharing. Refresh to try again.", as: .endSharing) {
        try await self.endSharing(scope, old)
      }
    }
  }

  /// The regular look. What time alone doesn't end waits for someone.
  func checkMembershipByTimer() async {
    let paused = logReturn.phase == .paused ? logReturn.problem : nil
    guard membershipFailure?.code.needsSomeone != true, paused?.needsSomeone != true else { return }
    await checkMembership()
  }

  func checkMembership() async {
    if accountChanged { reset() }
    guard !busy, !checkingMembership, let user = currentUser else { return }
    let unsettled = membershipFailure != nil || logReturn.phase != nil || pendingReturn != nil
    if unsettled || sharingPhase == .opening || sharingPhase == .checkFailed {
      await refresh()
      return
    }
    guard let old = record else {
      if let scope = try? scope() { await findLogs(scope) }
      return
    }
    guard recordedUser == user else { return }
    checkingMembership = true
    defer { checkingMembership = false }
    let start = revision
    func unchanged() -> Bool {
      !Task.isCancelled && !busy && currentUser == user && record == old && revision == start
    }
    let failure = "Couldn't sync. Tap to retry."
    do {
      let scope = try scope()
      let status = try await scope.client.status(of: old.logID)
      guard unchanged() else { return }
      membershipFailure = nil
      if status == .none {
        await run("Couldn’t finish ending sharing. Refresh to try again.", as: .endSharing) {
          try await self.endSharing(scope, old)
        }
      } else {
        try await refreshRoster(scope, old)
      }
      if unchanged(), message == failure { message = nil }
    } catch {
      if unchanged() {
        Report.problem(.checkSharing, error)
        membershipFailure = .check(SyncFailure.reason(error))
        message = failure
      }
    }
  }
}
