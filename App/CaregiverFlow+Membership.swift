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
        try await self.updateRoster(scope, record)
      } else {
        let summary = try await journal.joinSummary()
        try self.check(scope)
        self.page = .joined(count: summary.count, conflicts: conflicts)
      }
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
      case (.remove(let target), .owner) where self.members.contains(target):
        try await scope.client.removeMember(
          logID: record.logID, userID: target.id, joinID: target.joinID)
        try self.check(scope)
        try await self.updateRoster(scope, record)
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

  func updateRoster(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    let active = try await scope.client.activeMembers(logID: record.logID)
    try check(scope)
    showMembers(active)
  }

  private func showMembers(_ active: [PendingCaregiver]) {
    if active.contains(where: { !members.contains($0) }) { invite = nil }
    members = active
  }

  func checkMembership() async {
    guard !busy, !checkingMembership, let user = currentUser else { return }
    if case .opening = page {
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
      if status == .none {
        await run("Couldn’t finish ending sharing. Refresh to try again.") {
          try await self.endSharing(scope, old)
        }
      } else if status == .pending {
        eligibleMembership = nil
        page = .opening
      } else if status == .owner {
        let active = try await scope.client.activeMembers(logID: old.logID)
        guard unchanged() else { return }
        showMembers(active)
      }
      if unchanged(), message == failure { message = nil }
    } catch {
      if unchanged() { message = failure }
    }
  }
}
