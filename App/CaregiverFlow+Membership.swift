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
    case leave, delete
    case remove(PendingCaregiver)
  }

  func check(_ scope: Scope) throws {
    try Task.checkCancellation()
    guard scope.user == currentUser, scope.user == scope.client.userID else {
      throw MembershipError.forbidden
    }
  }

  func choose(_ choice: JoinChoice) async {
    await run("Couldn’t finish joining. Your entries are safe on this iPhone.") {
      let scope = try self.scope()
      let journal = try self.selectedJournal()
      switch self.page {
      case .choice(let shown):
        let latest = try await journal.joinSummary()
        try self.check(scope)
        if latest != shown {
          self.page = .choice(latest)
          self.message = "Your entries have changed. Check the count before choosing."
          return
        }
      case .resuming(let saved) where saved == choice: break
      default: throw MembershipError.forbidden
      }
      guard var record = try scope.file.read(), record.logID == self.record?.logID,
        record.joinID == self.record?.joinID,
        !record.completed, record.choice == nil || record.choice == choice
      else { throw MembershipError.forbidden }
      let status = try await scope.client.membership(logID: record.logID)
      guard status == .active || status == .owner else { throw MembershipError.forbidden }
      try self.check(scope)
      self.membershipFailure = nil
      record.choice = choice
      try scope.file.write(record)
      self.record = record
      self.page = .resuming(choice)
      let lines = try await self.joinLines(scope, record, journal)
      let conflicts = try await journal.finishJoin(
        logID: record.logID, joinID: record.joinID, choice: choice, lines: lines)
      try self.check(scope)
      record.completed = true
      try scope.file.write(record)
      self.record = record
      self.enableSync(scope, record)
      if SyncPolicy.realDataEnabled { await self.refreshJournal() }
      try self.check(scope)
      if status == .owner {
        self.page = .owner
      } else {
        let summary = try await journal.joinSummary()
        try self.check(scope)
        self.page = .joined(count: summary.count, conflicts: conflicts)
      }
      try await self.refreshRoster(scope, record)
    }
  }

  func confirm(_ action: Exit, enrollment: UUID) async {
    await run("Couldn’t update sharing. Refresh to check it.") {
      let scope = try self.scope()
      guard let record = self.record, record.joinID == enrollment else {
        throw MembershipError.forbidden
      }
      switch (action, self.page) {
      case (.leave, .choice), (.leave, .resuming), (.leave, .joined):
        guard !self.isOwner else { throw MembershipError.forbidden }
        try await scope.client.leave(logID: record.logID, joinID: enrollment)
      case (.delete, .owner):
        try await scope.client.deleteLog(logID: record.logID)
      case (.remove(let target), .owner)
      where self.roster?.contains(where: { $0.removalTarget == target }) == true:
        try await scope.client.removeMember(
          logID: record.logID, userID: target.id, joinID: target.joinID)
        try self.check(scope)
        self.roster = nil
        try await self.refreshRoster(scope, record)
        return
      default: throw MembershipError.forbidden
      }
      guard try await scope.client.membership(logID: record.logID) == .none else {
        throw MembershipError.unavailable
      }
      try self.check(scope)
      try await self.endSharing(scope, record)
    }
  }

  func endSharing(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    roster = nil
    invite = nil
    endedMembership = binding(scope, old)
    eligibleMembership = nil
    // A cold push must not restore this enrollment while teardown is suspended.
    let marked = Result { try scope.file.markEnded() }
    await stopSync()
    try check(scope)
    page = .opening
    try marked.get()
    try await selectedJournal().clearSyncState(SyncScope(accountID: scope.user, logID: old.logID))
    try check(scope)
    if try scope.file.read() != nil { try scope.file.clear() }
    reset()
    recordedUser = scope.user
    sharingEnded = true
    page = .ended
  }

  func showStatus(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.membership(logID: record.logID)
    try check(scope)
    membershipFailure = nil
    isOwner = status == .owner
    switch status {
    case .owner where record.wasOwner == true:
      enableSync(scope, record)
      page = .owner
      try await refreshRoster(scope, record)
    case .pending:
      roster = nil
      eligibleMembership = nil
      page = .opening
    case .active, .owner: try await showActive(scope, record)
    case .none:
      try await endSharing(scope, record)
    }
  }

  func refreshRoster(_ scope: Scope, _ old: CaregiverMembershipRecord) async throws {
    let start = revision
    let active: [RosterEntry]
    do {
      active = try await scope.client.roster(logID: old.logID)
    } catch {
      try check(scope)
      guard revision == start, record == old, endedMembership != binding(scope, old) else { return }
      if eligibleMembership != nil, SyncFailure.classify(error) == .offline {
        membershipFailure = .offlineRoster
        return
      }
      roster = nil
      if case MembershipError.forbidden = error {
        if busy {
          try await endSharing(scope, old)
        } else {
          await run("Couldn’t finish ending sharing. Refresh to try again.") {
            try await self.endSharing(scope, old)
          }
        }
      }
      return
    }
    try check(scope)
    guard revision == start, record == old, endedMembership != binding(scope, old) else { return }
    membershipFailure = nil
    guard active.contains(where: { $0.id == scope.user && $0.joinID == old.joinID }) else {
      roster = nil
      invite = nil
      eligibleMembership = nil
      page = .opening
      return
    }
    if active.contains(where: { !$0.isSelf && roster?.contains($0) != true }) { invite = nil }
    roster = active
  }

  func checkMembership() async {
    if accountChanged { reset() }
    guard !busy, !checkingMembership, let user = currentUser else { return }
    if membershipFailure != nil || sharingPhase == .opening || sharingPhase == .checkFailed {
      await refresh()
      return
    }
    guard let old = record, recordedUser == user else { return }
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
