import Core
import Foundation

/// Signing in brings a shared log back to this phone, without a code.
extension CaregiverFlow {
  enum LogReturnPhase { case loading, paused }

  struct LogReturnEvent: Equatable {
    let id = UUID()
    let message: String
  }

  struct LogReturn {
    /// Never on disk: it holds names.
    var found: AccountLogs?
    var phase: LogReturnPhase?
    /// The server registered this phone. Only then does the app retry by itself.
    var accepted = false
    var continues = false
    var asking = false
    var severalDevices: Set<UUID> = []
    var event: LogReturnEvent?
    var spoken: UUID?
  }

  static let lostLogMessage =
    "This account is no longer in a shared log. You need a code to join one. "
    + "Your entries stay on this iPhone."
  static let changedEntriesMessage =
    "Your entries have changed. Check the count and dates before choosing."

  private var canReturn: Bool {
    currentUser != nil && !accountChanged && disconnectingUser != currentUser && record == nil
      && logReturn.phase == nil
  }

  var offeredLogs: [AccountLog] {
    switch page {
    case .home, .ended, .create, .unusableInvite: canReturn ? logReturn.found?.logs ?? [] : []
    default: []
    }
  }

  var lostLog: Bool {
    guard case .home = page, canReturn, !sharingEnded, let found = logReturn.found else {
      return false
    }
    return found.logs.isEmpty && found.wasInLog
  }

  var asksHistory: Bool {
    if case .choice = page { logReturn.asking } else { false }
  }

  func speaks(_ event: LogReturnEvent) -> Bool {
    guard logReturn.spoken != event.id else { return false }
    logReturn.spoken = event.id
    return true
  }

  /// A failure shows nothing: it proves neither access nor removal.
  func findLogs(_ scope: Scope) async {
    guard SyncPolicy.realDataEnabled, disconnectingUser != scope.user else { return }
    let start = revision
    guard let found = try? await scope.client.accountLogs(), (try? check(scope)) != nil,
      revision == start, record == nil
    else { return }
    let wasLost = lostLog
    logReturn.found = found
    if lostLog, !wasLost { announce(Self.lostLogMessage) }
  }

  func openHome(_ scope: Scope) async throws {
    await findLogs(scope)
    try check(scope)
    if case .opening = page { page = .home }
  }

  func findSeveralDevices(_ scope: Scope, _ old: CaregiverMembershipRecord) async {
    let start = revision
    let several = try? await scope.client.membersOnSeveralDevices(logID: old.logID)
    guard revision == start, record == old else { return }
    logReturn.severalDevices = several ?? []
  }

  func useLog(_ log: AccountLog) async {
    guard !busy, !account.isErasing, offeredLogs.contains(log) else { return }
    startLoading()
    await run(Self.returnFailure) {
      let scope = try self.scope()
      try self.save(PendingLogReturn(logID: log.id), scope)
      try await self.load(scope, accepting: true)
    }
    settle()
  }

  func continueReturn() async {
    guard logReturn.phase == .paused else { return }
    startLoading()
    logReturn.continues = true
    await refresh()
    settle()
  }

  func retryReturn() async {
    guard !busy, logReturn.phase == .paused, logReturn.accepted else { return }
    await refresh()
  }

  func chooseAfterReturn(
    _ choice: JoinChoice, _ pending: PendingLogReturn, _ answer: BirthDetailsAnswer?
  ) async {
    guard !busy, !account.isErasing, case .choice = page, let record else { return }
    var decision: BirthDetailsDecision?
    await run(Self.returnFailure) {
      decision = try await self.details(for: choice, answer, record, self.scope())
    }
    guard let decision, !busy, case .choice(let shown) = page, self.record == record else { return }
    startLoading()
    await run(Self.returnFailure) {
      let scope = try self.scope()
      var answered = pending
      answered.choice = choice
      answered.summary = shown
      try await self.keepDetails(decision, record, scope)
      try self.save(answered, scope)
      try await self.load(scope, accepting: false)
    }
    settle()
  }

  var pendingReturn: PendingLogReturn? { (try? scope().file.readReturn()) ?? nil }

  /// - Returns: Whether a return is under way, so nothing else may decide about this log.
  func resumeReturn(_ scope: Scope) async throws -> Bool {
    guard let pending = try scope.file.readReturn() else { return false }
    guard try scope.file.read() == nil else {
      try scope.file.clearReturn()
      return false
    }
    guard disconnectingUser != scope.user else { return true }
    if case .choice(let shown) = page, let record {
      let asks = try await stillAsks(scope, pending, record, shown)
      if asks { return true }
    }
    guard try scope.file.readReturn() != nil else { return true }
    let accepting = logReturn.continues
    logReturn.continues = false
    try await load(scope, accepting: accepting)
    return true
  }

  /// Leaving from the history question. No membership file exists yet.
  func finishReturnExit(_ scope: Scope, key: UUID) async throws -> Bool {
    guard try scope.file.readReturn() != nil, let record else { return false }
    let known = try await scope.client.recoverLog(caregiverID: key)
    try check(scope)
    if known == nil {
      try await verifyEnded(scope, record)
      try check(scope)
      try await endSharing(scope, record)
    }
    return true
  }

  /// Sign-out and deletion: stops loading and waits for it before anything is cleared.
  func cancelReturn() async {
    if logReturn.phase != nil || pendingReturn != nil {
      await drainForErase()
    } else {
      forgetReturn()
    }
  }

  func forgetReturn() {
    logReturn = LogReturn()
    guard let recordedUser else { return }
    try? CaregiverMembershipFile(directory: directory, project: project, userID: recordedUser)
      .clearReturn()
  }
}
