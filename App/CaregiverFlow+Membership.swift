import Core
import Foundation

extension CaregiverFlow {
  struct Scope {
    let user: UUID
    let client: any MembershipClient
    let file: CaregiverMembershipFile
  }

  func signIn() async {
    await run("Couldn’t sign in. Try again.") { try await self.account.signIn() }
    if currentUser != nil { await refresh() }
  }

  func makeInvite() async {
    await run("Couldn’t create an invite. Try again.") {
      let scope = try self.scope()
      guard case .owner = self.page, let id = self.record?.logID else {
        throw MembershipError.forbidden
      }
      let invite = try await scope.client.createInvite(logID: id)
      try self.check(scope)
      self.invite = invite
    }
  }

  enum Exit {
    case leave, end, delete
    case remove(PendingCaregiver)
  }

  func check(_ scope: Scope) throws {
    try Task.checkCancellation()
    guard scope.user == currentUser, scope.user == scope.client.userID else {
      throw MembershipError.forbidden
    }
  }

  @discardableResult
  func requestChoice(
    _ scope: Scope, _ saved: CaregiverMembershipRecord, _ latest: JoinSummary
  ) throws -> CaregiverMembershipRecord {
    try check(scope)
    var value = saved
    value.choice = nil
    value.summary = nil
    value.completed = false
    try scope.file.write(value)
    message = Self.changedEntriesMessage
    eligibleMembership = nil
    record = value
    page = .choice(latest)
    return value
  }

  func choose(_ choice: JoinChoice, details answer: BirthDetailsAnswer? = nil) async {
    if let pendingReturn { return await chooseAfterReturn(choice, pendingReturn, answer) }
    await run("Couldn’t finish joining. Your entries are safe on this iPhone.") {
      let scope = try self.scope()
      let journal = try self.selectedJournal()
      guard var record = try scope.file.read(), record.logID == self.record?.logID,
        record.joinID == self.record?.joinID,
        !record.completed, record.choice == nil || record.choice == choice
      else { throw MembershipError.forbidden }
      switch self.page {
      case .choice(let shown):
        record.summary = shown
      case .resuming(let saved) where saved == choice: break
      default: throw MembershipError.forbidden
      }
      let conflicts: Int?
      do {
        try await journal.checkJoinHistory(
          logID: record.logID, joinID: record.joinID, summary: record.summary,
          scope: self.binding(scope, record).scope)
        try self.check(scope)
        let status = try await scope.client.membership(logID: record.logID)
        guard status == .active || status == .owner else { throw MembershipError.forbidden }
        try self.check(scope)
        self.isOwner = status == .owner
        guard try await self.settleDetails(choice, answer, record, scope) else { return }
        try self.saveChoice(choice, record: &record, scope: scope)
        let lines = try await self.joinLines(scope, record, journal)
        // Settings and the other caregivers can change details while the log loads.
        guard try await self.settleDetails(choice, nil, record, scope) else { return }
        self.invalidateUndo()
        conflicts = try await journal.finishJoin(
          logID: record.logID, joinID: record.joinID, choice: choice, summary: record.summary,
          lines: lines, scope: self.binding(scope, record).scope)
      } catch let change as JoinHistoryChanged {
        try self.requestChoice(scope, record, change.latest)
        return
      }
      try self.check(scope)
      record.completed = true
      try scope.file.write(record)
      self.record = record
      self.enableSync(scope, record)
      if SyncPolicy.realDataEnabled { await self.refreshJournal() }
      try self.check(scope)
      if self.isOwner {
        self.page = .owner
      } else {
        self.page = .joined(conflicts: conflicts)
      }
      try await self.refreshRoster(scope, record)
    }
  }

  private func saveChoice(
    _ choice: JoinChoice, record: inout CaregiverMembershipRecord, scope: Scope
  ) throws {
    membershipFailure = nil
    record.choice = choice
    try scope.file.write(record)
    self.record = record
    page = .resuming(choice)
  }
}

extension CaregiverFlow {
  func verifyEnded(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.membership(logID: old.logID)
    try check(scope)
    if status == .none { return }
    guard status == .active || status == .owner else { throw MembershipError.unavailable }
    let active = try await scope.client.roster(logID: old.logID)
    guard let join = active.first(where: { $0.id == scope.user })?.joinID, join != old.joinID
    else { throw MembershipError.unavailable }
  }

  func confirm(_ action: Exit, enrollment: UUID) async {
    await run("Couldn’t update sharing. Refresh to check it.") {
      let scope = try self.scope()
      guard let record = self.record, record.joinID == enrollment,
        self.binding(scope, record) != self.endedMembership, self.disconnectingUser != scope.user
      else {
        throw MembershipError.forbidden
      }
      // An RPC can commit before its reply is lost. Only recovery determines the outcome.
      switch (action, self.page) {
      case (.leave, .choice), (.leave, .resuming), (.leave, .joined):
        guard !self.isOwner else { throw MembershipError.forbidden }
        try? await scope.client.leave(logID: record.logID, joinID: enrollment)
      case (.end, .owner) where self.isOwner:
        try? await scope.client.endSharing(logID: record.logID)
      case (.delete, .owner):
        try? await scope.client.deleteLog(logID: record.logID)
      case (.remove(let target), .owner)
      where self.roster?.contains(where: { $0.removalTarget == target }) == true:
        try? await scope.client.removeMember(
          logID: record.logID, userID: target.id, joinID: target.joinID)
      default: throw MembershipError.forbidden
      }
      try self.check(scope)
      do {
        try await self.restoreAfterExit(scope)
      } catch {
        try self.check(scope)
        self.membershipFailure = .check(SyncFailure.classify(error))
        throw error
      }
      guard self.record?.logID == record.logID, self.enrollment == enrollment else { return }
      if case .remove(let target) = action {
        guard self.isOwner, let roster = self.roster else { throw MembershipError.unavailable }
        if roster.contains(where: { $0.joinID == target.joinID }) {
          self.message = "This caregiver still has access. Try again."
        }
      } else {
        self.message = "Sharing is still on. Try again."
      }
    }
  }

  func endSharing(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    roster = nil
    invite = nil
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
    let status = try await scope.client.membership(logID: record.logID)
    try check(scope)
    if checkingExit && status == .pending { throw MembershipError.unavailable }
    membershipFailure = nil
    isOwner = status == .owner
    switch status {
    case .owner where record.wasOwner == true && !SyncPolicy.realDataEnabled:
      enableSync(scope, record)
      page = .owner
    case .pending:
      roster = nil
      eligibleMembership = nil
      page = .opening
      return
    case .active, .owner: try await showActive(scope, record)
    case .none:
      try await endSharing(scope, record)
      return
    }
    guard let current = self.record else { throw MembershipError.unavailable }
    try await refreshRoster(scope, current, checkingExit: checkingExit)
  }

  func refreshRoster(
    _ scope: Scope, _ old: CaregiverMembershipRecord, checkingExit: Bool = false
  ) async throws {
    let start = revision
    let active: [RosterEntry]
    do {
      active = try await scope.client.roster(logID: old.logID)
    } catch {
      try check(scope)
      if checkingExit { throw error }
      guard revision == start, record == old, endedMembership != binding(scope, old) else { return }
      if eligibleMembership != nil, SyncFailure.classify(error) == .offline {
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
      guard ownJoin == old.joinID, !isOwner || active.allSatisfy({ $0.joinID != nil }) else {
        throw MembershipError.unavailable
      }
    }
    guard let join = ownJoin else {
      roster = nil
      invite = nil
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
      await run("Couldn’t finish ending sharing. Refresh to try again.") {
        try await self.endSharing(scope, old)
      }
    }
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
      let status = try await scope.client.membership(logID: old.logID)
      guard unchanged() else { return }
      membershipFailure = nil
      if status == .none {
        await run("Couldn’t finish ending sharing. Refresh to try again.") {
          try await self.endSharing(scope, old)
        }
      } else if status == .pending {
        roster = nil
        eligibleMembership = nil
        page = .opening
      } else {
        try await refreshRoster(scope, old)
      }
      if unchanged(), message == failure { message = nil }
    } catch {
      if unchanged() {
        membershipFailure = .check(SyncFailure.classify(error))
        message = failure
      }
    }
  }
}
