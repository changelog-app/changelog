import Core
import Foundation

extension CaregiverFlow {
  struct LiveMembership: Equatable, Codable {
    let user: UUID
    let log: UUID
    let join: UUID
    // Bindings written before real sync were always practice.
    private var real: Bool?

    init(user: UUID, log: UUID, join: UUID) {
      self.user = user
      self.log = log
      self.join = join
      real = SyncPolicy.realDataEnabled ? true : nil
    }

    var practice: Bool { real != true }
    var scope: SyncScope { SyncScope(accountID: user, logID: log, practice: practice) }
  }

  var liveMembership: LiveMembership? {
    guard eligibleMembership?.practice == !SyncPolicy.realDataEnabled,
      let user = currentUser, disconnectingUser != user,
      eligibleMembership?.user == user, eligibleMembership != endedMembership
    else { return nil }
    return eligibleMembership
  }

  func practiceJournal(for member: LiveMembership) throws -> Journal {
    guard liveMembership == member else { throw MembershipError.forbidden }
    return try selectedJournal()
  }

  func binding(_ scope: Scope, _ record: CaregiverMembershipRecord) -> LiveMembership {
    LiveMembership(user: scope.user, log: record.logID, join: record.joinID)
  }

  func enableSync(_ scope: Scope, _ record: CaregiverMembershipRecord) {
    eligibleMembership = binding(scope, record)
  }

  // Only a successful Create reply carries consent to add this phone's history.
  func completeCreation(_ scope: Scope, _ value: CaregiverMembershipRecord) async throws {
    let journal = try selectedJournal()
    let summary = try await journal.joinSummary()
    try check(scope)
    invalidateUndo()
    try await keepDetails(createdDetails, value, scope)
    try await journal.finishJoin(
      logID: value.logID, joinID: value.joinID, choice: .add, summary: summary,
      lines: [], scope: binding(scope, value).scope)
    try check(scope)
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
    if busy {
      await refresh()
      return
    }
    await run("Couldn’t finish ending sharing. Refresh to try again.") {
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
    if SyncPolicy.realDataEnabled || cached.wasOwner != true {
      guard cached.completed,
        try await selectedJournal().joinReceipt(
          logID: cached.logID, joinID: cached.joinID, scope: binding(scope, cached).scope
        )?.completed == true
      else { return }
    }
    try check(scope)
    guard start == revision, disconnectingUser != scope.user, try !scope.file.hasEnded() else {
      return
    }
    enableSync(scope, cached)
  }

  /// Back in a log this phone shared before: resume if nothing is new here, else ask about the
  /// entries the log lacks.
  func openReceipt(
    _ scope: Scope, _ value: CaregiverMembershipRecord, _ journal: Journal
  ) async throws -> (JoinReceipt?, missing: JoinSummary?) {
    let syncScope = binding(scope, value).scope
    func receipt() async throws -> JoinReceipt? {
      let receipt = try await journal.joinReceipt(
        logID: value.logID, joinID: value.joinID, scope: syncScope)
      try check(scope)
      return receipt
    }
    if let current = try await receipt() { return (current, nil) }
    guard !syncScope.practice else { return (nil, nil) }
    var back = try await journal.returnToLog(joinID: value.joinID, scope: syncScope)
    if back == .compare {
      let lines = try await joinLines(scope, value, journal)
      back = try await journal.returnToLog(joinID: value.joinID, scope: syncScope, lines: lines)
    }
    try check(scope)
    switch back {
    case .resumed: return (try await receipt(), nil)
    case .choose(let summary): return (nil, summary)
    case .first, .compare: return (nil, nil)
    }
  }

  func joinLines(
    _ scope: Scope, _ record: CaregiverMembershipRecord, _ journal: Journal
  ) async throws -> [String] {
    let lines = try await scope.client.fetchLines(logID: record.logID)
    try check(scope)
    guard let id = try await journal.sharingCaregiverID() else { throw MembershipError.forbidden }
    try check(scope)
    let membership = try await scope.client.recoverLog(
      caregiverID: recoveryKey(id, scope.user, project))
    try check(scope)
    guard membership?.joinID == record.joinID, membership?.logID == record.logID else {
      throw MembershipError.forbidden
    }
    return lines
  }

  func showActive(_ scope: Scope, _ saved: CaregiverMembershipRecord) async throws {
    var value = saved
    let journal = try selectedJournal()
    let syncScope = binding(scope, value).scope
    let (receipt, missing) = try await openReceipt(scope, value, journal)
    if let receipt {
      value.choice = receipt.choice
      value.summary = receipt.summary
      value.completed = receipt.completed
    } else if saved.completed {
      value.choice = nil
      value.summary = nil
      value.completed = false
    }
    if !value.completed, value.choice != nil {
      do {
        try await journal.checkJoinHistory(
          logID: value.logID, joinID: value.joinID, summary: value.summary, scope: syncScope)
        try check(scope)
      } catch let change as JoinHistoryChanged {
        try requestChoice(scope, value, change.latest)
        return
      }
    }
    if saved != value { try scope.file.write(value) }
    record = value
    if value.completed {
      enableSync(scope, value)
      if isOwner {
        page = .owner
        return
      }
    } else {
      eligibleMembership = nil
    }
    if value.completed {
      page = .joined(conflicts: receipt?.conflictCount)
    } else if let choice = value.choice {
      page = .resuming(choice)
    } else {
      let summary = if let missing { missing } else { try await journal.joinSummary() }
      try check(scope)
      page = .choice(summary)
    }
  }
}
