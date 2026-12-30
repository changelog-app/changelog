import Core
import Foundation

/// The steps of a return. They pick up wherever the last attempt stopped.
extension CaregiverFlow {
  static let returnFailure =
    "Couldn’t load the shared log. Your entries are safe on this iPhone."

  func announce(_ message: String) { logReturn.event = .init(message: message) }

  func startLoading() {
    logReturn.phase = .loading
    announce("Loading your shared log…")
  }

  /// Something stopped the operation before it could say how it ended.
  func settle() {
    guard !busy, logReturn.phase == .loading else { return }
    logReturn.phase = pendingReturn == nil ? nil : .paused
  }

  func save(_ pending: PendingLogReturn, _ scope: Scope) throws {
    do {
      guard try scope.file.read() == nil else { throw MembershipError.forbidden }
      try scope.file.writeReturn(pending)
    } catch {
      logReturn.phase = nil
      throw error
    }
  }

  func load(_ scope: Scope, accepting: Bool) async throws {
    record = nil
    scannedCode = nil
    page = .home
    logReturn.asking = false
    if logReturn.phase == nil { logReturn.phase = .loading }
    do {
      try await advance(scope, accepting: accepting)
    } catch {
      guard currentUser == scope.user, record == nil,
        let pending = try scope.file.readReturn()
      else { throw error }
      logReturn.accepted = pending.joinID != nil
      logReturn.phase = .paused
      let message = "Loading paused"
      if !Task.isCancelled, logReturn.event?.message != message { announce(message) }
    }
  }

  private func advance(_ scope: Scope, accepting: Bool) async throws {
    guard var pending = try scope.file.readReturn() else { return }
    let journal = try selectedJournal()
    let key = recoveryKey(try await prepareSharing(journal), scope.user, project)
    try check(scope)
    let joinID: UUID?
    if pending.joinID == nil, accepting {
      do {
        joinID = try await scope.client.returnToLog(logID: pending.logID, caregiverID: key)
      } catch MembershipError.forbidden {
        joinID = nil
      }
    } else {
      joinID = try await knownJoin(scope, pending, key)
    }
    try check(scope)
    guard let joinID else { return try await dropReturn(scope) }
    pending.joinID = joinID
    try scope.file.writeReturn(pending)
    try scope.file.clearEnded()
    sharingEnded = false
    membershipFailure = nil
    logReturn.accepted = true
    logReturn.phase = .loading
    do {
      try await merge(scope, pending, joinID, journal)
    } catch MembershipError.forbidden {
      try check(scope)
      let known = try await knownJoin(scope, pending, key)
      try check(scope)
      guard known == nil else { throw MembershipError.unavailable }
      try await dropReturn(scope)
    }
  }

  /// The phone's own registration. Someone removed and added again has another join ID.
  private func knownJoin(
    _ scope: Scope, _ pending: PendingLogReturn, _ key: UUID
  ) async throws -> UUID? {
    let known = try await scope.client.recoverLog(caregiverID: key)
    guard let known, known.logID == pending.logID,
      pending.joinID == nil || pending.joinID == known.joinID
    else { return nil }
    return known.joinID
  }

  private func merge(
    _ scope: Scope, _ pending: PendingLogReturn, _ joinID: UUID, _ journal: Journal
  ) async throws {
    let value = CaregiverMembershipRecord(logID: pending.logID, joinID: joinID)
    let syncScope = binding(scope, value).scope
    let status = try await scope.client.membership(logID: value.logID)
    try check(scope)
    guard status == .active || status == .owner else { throw MembershipError.forbidden }
    isOwner = status == .owner
    let receipt = try await journal.joinReceipt(
      logID: value.logID, joinID: joinID, scope: syncScope)
    if receipt?.completed == true { return try await completeReturn(scope, value, journal) }

    let lines = try await joinLines(scope, value, journal)
    var pending = pending
    let changed = try await dropChangedAnswer(&pending, value, scope)
    var answer: (choice: JoinChoice, summary: JoinSummary?)?
    if let receipt, !changed {
      // The merge may have begun. Its own answer finishes it, unless the entries changed.
      answer = (receipt.choice, receipt.summary)
    } else {
      switch try await journal.returnBySignIn(joinID: joinID, scope: syncScope, lines: lines) {
      case .resumed: break
      case .choose(let missing) where missing.count == 0: answer = (.add, missing)
      case .choose(let missing):
        guard let choice = pending.choice, pending.summary == missing else {
          try await ask(scope, pending, value, missing)
          if changed { message = BirthDetailsQuestion.changedNote }
          return
        }
        answer = (choice, missing)
      case .first, .compare: throw MembershipError.unavailable
      }
    }
    try check(scope)
    invalidateUndo()
    while let next = answer {
      do {
        try await journal.finishJoin(
          logID: value.logID, joinID: joinID, choice: next.choice, summary: next.summary,
          lines: lines, scope: syncScope)
        answer = nil
      } catch let change as JoinHistoryChanged {
        guard change.latest.count == 0 else {
          return try await ask(scope, pending, value, change.latest)
        }
        answer = (.add, change.latest)
      }
      try check(scope)
    }
    try await completeReturn(scope, value, journal)
  }

  /// This phone's birth date or sex changed after "include": the whole choice is asked again.
  private func dropChangedAnswer(
    _ pending: inout PendingLogReturn, _ value: CaregiverMembershipRecord, _ scope: Scope
  ) async throws -> Bool {
    if try await answerHolds(value, scope) { return false }
    (pending.choice, pending.summary) = (nil, nil)
    try scope.file.writeReturn(pending)
    try await selectedJournal().dropBirthDetailsAnswer(
      joinID: value.joinID, scope: binding(scope, value).scope)
    try check(scope)
    return true
  }

  private func ask(
    _ scope: Scope, _ old: PendingLogReturn, _ value: CaregiverMembershipRecord,
    _ missing: JoinSummary
  ) async throws {
    try check(scope)
    if old.choice != nil { message = Self.changedEntriesMessage }
    var pending = old
    pending.choice = nil
    pending.summary = nil
    try scope.file.writeReturn(pending)
    record = value
    page = .choice(missing)
    logReturn.phase = nil
    logReturn.accepted = false
    logReturn.asking = true
    try await refreshRoster(scope, value)
  }

  /// The question stays open: ask about today's entries, and only while still a member.
  func stillAsks(
    _ scope: Scope, _ pending: PendingLogReturn, _ record: CaregiverMembershipRecord,
    _ shown: JoinSummary
  ) async throws -> Bool {
    let journal = try selectedJournal()
    let key = recoveryKey(try await prepareSharing(journal), scope.user, project)
    let known = try await knownJoin(scope, pending, key)
    try check(scope)
    guard known != nil else {
      try await dropReturn(scope)
      return true
    }
    membershipFailure = nil
    do {
      try await journal.checkJoinHistory(
        logID: record.logID, joinID: record.joinID, summary: shown,
        scope: binding(scope, record).scope)
    } catch let change as JoinHistoryChanged {
      guard change.latest.count > 0 else { return false }
      page = .choice(change.latest)
    }
    try await refreshRoster(scope, record)
    return true
  }

  private func completeReturn(
    _ scope: Scope, _ old: CaregiverMembershipRecord, _ journal: Journal
  ) async throws {
    let receipt = try await journal.joinReceipt(
      logID: old.logID, joinID: old.joinID, scope: binding(scope, old).scope)
    try check(scope)
    var value = old
    value.choice = receipt?.choice
    value.summary = receipt?.summary
    value.completed = true
    try scope.file.write(value)
    try scope.file.clearReturn()
    record = value
    enableSync(scope, value)
    await refreshJournal()
    try check(scope)
    page = isOwner ? .owner : .joined(conflicts: receipt?.conflictCount)
    logReturn.phase = nil
    logReturn.accepted = false
    announce("Your shared log is ready")
    try await refreshRoster(scope, value)
  }

  func dropReturn(_ scope: Scope) async throws {
    try scope.file.clearReturn()
    logReturn = LogReturn()
    record = nil
    membershipFailure = nil
    page = .home
    await findLogs(scope)
  }
}
