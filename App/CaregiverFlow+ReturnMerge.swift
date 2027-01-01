import Core
import Foundation

/// The steps of a return. They pick up wherever the last attempt stopped.
extension CaregiverFlow {
  static let returnFailure =
    "Couldn’t load the shared log. Your entries are safe on this iPhone."

  func announce(_ message: String) { logReturn.event = .init(message: message) }

  static let loadingMessage = "Loading your shared log…"

  func startLoading(_ message: String = loadingMessage) {
    logReturn.phase = .loading
    logReturn.notice = nil
    announce(message)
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
    // After a code the page itself waits. The person asked for this just now.
    let byCode = try scope.file.readReturn()?.byCode == true
    page = byCode ? .opening : .home
    logReturn.asking = false
    logReturn.problem = nil
    if logReturn.phase == nil, !byCode { logReturn.phase = .loading }
    do {
      try await advance(scope, accepting: accepting)
    } catch {
      guard currentUser == scope.user, record == nil,
        let pending = try scope.file.readReturn()
      else { throw error }
      page = .home
      logReturn.accepted = pending.joinID != nil
      logReturn.problem = SyncFailure.reason(error)
      logReturn.waiting = KeyWait(
        user: scope.user, id: pending.logID, keyCheck: pending.keyCheck)
      logReturn.phase = .paused
      let message = "Loading paused"
      if !Task.isCancelled, logReturn.event?.message != message { announce(message) }
      // After a launch nobody knows yet how many people are in the log.
      if logReturn.problem == .keyMissing, logReturn.found == nil { await findLogs(scope) }
    }
  }

  private func advance(_ scope: Scope, accepting: Bool) async throws {
    guard var pending = try scope.file.readReturn() else { return }
    let journal = selectedJournal()
    let key = recoveryKey(try await prepareSharing(journal), scope.user, project)
    try check(scope)
    var joinID: UUID?
    if pending.joinID != nil || !accepting { joinID = try await knownJoin(scope, pending, key) }
    if pending.joinID == nil, joinID == nil {
      // Chosen before, and the phone isn't registered yet: it goes on if the log is still there.
      if !accepting, try await scope.client.status(of: pending.logID) == .none {
        try check(scope)
        return try await dropReturn(scope)
      }
      try check(scope)
      do {
        // The server registers a phone only once it can read the log.
        _ = try scope.client.key(of: pending.logID, check: pending.keyCheck)
        joinID = try await scope.client.returnToLog(pending.logID, nonce: key)
      } catch MembershipError.forbidden {
        joinID = nil
      }
    }
    try check(scope)
    guard let joinID else { return try await dropReturn(scope) }
    pending.joinID = joinID
    try scope.file.writeReturn(pending)
    try scope.file.clearEnded()
    sharingEnded = false
    membershipFailure = nil
    logReturn.accepted = true
    if pending.byCode != true { logReturn.phase = .loading }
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
    let known = try await scope.client.recoverLog(nonce: key)
    guard let known, known.logID == pending.logID,
      known.keyCheck == pending.keyCheck,
      pending.joinID == nil || pending.joinID == known.caregiverID
    else { return nil }
    return known.caregiverID
  }

  private func merge(
    _ scope: Scope, _ pending: PendingLogReturn, _ joinID: UUID, _ journal: Journal
  ) async throws {
    let value = CaregiverMembershipRecord(
      logID: pending.logID, joinID: joinID, keyCheck: pending.keyCheck,
      wasOwner: pending.created)
    let syncScope = binding(scope, value).scope
    let status = try await scope.client.status(of: value.logID)
    try check(scope)
    guard status == .active || status == .owner else { throw MembershipError.forbidden }
    isOwner = status == .owner
    let arrived = try await arrived(scope, value, pending, journal)
    guard !arrived.needsUpdate else { throw SyncFailure.needsUpdate }
    var pending = pending
    let receipt = try await savedAnswer(&pending, scope, joinID, syncScope, journal)
    _ = try await journal.stageBirthDetails(arrived, joinID: joinID, scope: syncScope)
    try check(scope)
    let changed = try await dropChangedAnswer(&pending, value, scope)
    // Whoever started the log on this phone already said yes to every entry here.
    let created = pending.created == true && isOwner && !changed
    var answer: Answer?
    if let receipt, !changed {
      // The merge may have begun. Its own answer finishes it, unless the entries changed.
      answer = (receipt.choice, receipt.summary)
    } else if created {
      answer = (.add, try await journal.joinSummary())
    } else if let missing = try await missingEntries(pending, arrived, joinID, syncScope, journal) {
      if let choice = pending.choice, pending.summary == missing {
        answer = (choice, missing)
      } else if missing.count == 0, pending.byCode != true {
        answer = (.add, missing)
      } else {
        try await ask(scope, pending, value, missing)
        if changed { message = BirthDetailsQuestion.changedNote }
        return
      }
    }
    guard try await finish(answer, scope, pending, value, (arrived, created)) else { return }
    try await completeReturn(scope, value, journal, asked: pending.byCode != true)
  }

  /// The answer this phone has on disk, finished or not. An older version that ran since ends it.
  private func savedAnswer(
    _ pending: inout PendingLogReturn, _ scope: Scope, _ joinID: UUID, _ syncScope: SyncScope,
    _ journal: Journal
  ) async throws -> JoinReceipt? {
    let receipt = try await journal.joinAnswer(joinID: joinID, scope: syncScope)
    try check(scope)
    guard receipt?.completed == true else { return receipt }
    // First: once the receipt is gone, a yes from before would cover what the older version saved.
    if pending.created != nil || pending.choice != nil {
      (pending.choice, pending.summary, pending.created) = (nil, nil, nil)
      try scope.file.writeReturn(pending)
    }
    let stopped = try await journal.stopAfterOlderBuild()
    try check(scope)
    return stopped ? nil : receipt
  }

  /// - Returns: Whether the entries are in. False: it asks again.
  private func finish(
    _ answer: Answer?, _ scope: Scope, _ pending: PendingLogReturn,
    _ value: CaregiverMembershipRecord, _ log: (arrived: ArrivedUploads, created: Bool)
  ) async throws -> Bool {
    let journal = selectedJournal()
    try check(scope)
    invalidateUndo()
    var (answer, pending) = (answer, pending)
    while let next = answer {
      do {
        try await journal.finishJoin(
          logID: value.logID, joinID: value.joinID, choice: next.choice, summary: next.summary,
          arrived: log.arrived, scope: binding(scope, value).scope)
        answer = nil
      } catch let change as JoinHistoryChanged {
        guard log.created || (change.latest.count == 0 && pending.byCode != true) else {
          try await ask(scope, pending, value, change.latest)
          return false
        }
        answer = (.add, change.latest)
      } catch is BirthDetailsChanged {
        _ = try await dropChangedAnswer(&pending, value, scope)
        try await ask(scope, pending, value, try await journal.joinSummary())
        message = BirthDetailsQuestion.changedNote
        return false
      }
      try check(scope)
    }
    return true
  }

  private typealias Answer = (choice: JoinChoice, summary: JoinSummary?)

  /// - Returns: What only this phone has. Nil: it goes on with the log it already shared.
  private func missingEntries(
    _ pending: PendingLogReturn, _ arrived: ArrivedUploads, _ joinID: UUID, _ scope: SyncScope,
    _ journal: Journal
  ) async throws -> JoinSummary? {
    let back =
      pending.byCode == true
      ? try await journal.returnToLog(joinID: joinID, scope: scope, arrived: arrived)
      : try await journal.returnBySignIn(joinID: joinID, scope: scope, arrived: arrived)
    return switch back {
    case .resumed: nil
    case .choose(let summary): summary
    case .first, .compare: try await journal.joinSummary()
    }
  }

  /// Everything in the log, read while this phone was still in it.
  private func arrived(
    _ scope: Scope, _ value: CaregiverMembershipRecord, _ pending: PendingLogReturn,
    _ journal: Journal
  ) async throws -> ArrivedUploads {
    let arrived = try await scope.client.arrived(in: value.logID, check: value.keyCheck)
    try check(scope)
    guard let id = try await journal.sharingCaregiverID() else { throw MembershipError.forbidden }
    try check(scope)
    let known = try await knownJoin(scope, pending, recoveryKey(id, scope.user, project))
    try check(scope)
    guard known == value.joinID else { throw MembershipError.forbidden }
    return arrived
  }

  /// Birth date or sex changed after "include", here or in the log: the whole choice is asked again.
  private func dropChangedAnswer(
    _ pending: inout PendingLogReturn, _ value: CaregiverMembershipRecord, _ scope: Scope
  ) async throws -> Bool {
    let journal = selectedJournal()
    let syncScope = binding(scope, value).scope
    let holds = try await journal.birthDetailsAnswerHolds(joinID: value.joinID, scope: syncScope)
    try check(scope)
    if holds { return false }
    (pending.choice, pending.summary, pending.created) = (nil, nil, nil)
    try scope.file.writeReturn(pending)
    try await journal.dropBirthDetailsAnswer(joinID: value.joinID, scope: syncScope)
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
    logReturn.asking = pending.byCode != true
    try await refreshRoster(scope, value)
  }

  /// The question stays open: ask about today's entries, and only while still a member.
  func stillAsks(
    _ scope: Scope, _ pending: PendingLogReturn, _ record: CaregiverMembershipRecord,
    _ shown: JoinSummary
  ) async throws -> Bool {
    let journal = selectedJournal()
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
    _ scope: Scope, _ old: CaregiverMembershipRecord, _ journal: Journal,
    asked: Bool
  ) async throws {
    let receipt = try await journal.joinAnswer(
      joinID: old.joinID, scope: binding(scope, old).scope)
    try check(scope)
    var value = old
    value.choice = receipt?.choice
    value.summary = receipt?.summary
    value.completed = true
    try scope.file.write(value)
    try scope.file.clearReturn()
    try scope.file.clearSwitch()
    sharingSwitch = nil
    scope.client.keychain.repairICloud(for: value.logID, check: value.keyCheck)
    record = value
    enableSync(scope, value)
    await refreshJournal()
    try check(scope)
    page = isOwner ? .owner : .joined(conflicts: receipt?.conflictCount)
    logReturn.phase = nil
    logReturn.accepted = false
    if asked { announce("Your shared log is ready") }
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
