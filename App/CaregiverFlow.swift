import Core
import Foundation
import Observation

@MainActor @Observable
final class CaregiverFlow {
  enum Page {
    case opening, home, create, checkingInvite, unusableInvite, owner, ended
    case join
    case choice(JoinSummary)
    case joined(conflicts: Int?)
  }

  let account: any AccountService
  let directory: URL
  let project: String
  typealias RecoveryKey = @Sendable (UUID, UUID, String) -> UUID
  let recoveryKey: RecoveryKey
  private let realJournal: Journal
  let refreshJournal: () async -> Void
  let stopSync: () async -> Void
  typealias PrepareSharing = @Sendable (Journal) async throws -> UUID
  let prepareSharing: PrepareSharing
  private let client: MembershipClient?
  /// Loads what is new before a log is deleted. Throws if it couldn't.
  @ObservationIgnored var catchUp: (() async throws -> Void)?
  @ObservationIgnored var retrySync: () async -> Void = {}
  var record: CaregiverMembershipRecord? {
    didSet {
      if oldValue?.logID != record?.logID || oldValue?.joinID != record?.joinID {
        invalidateUndo()
        revision &+= 1
        roster = nil
        invite = nil
        keyCode = nil
        membershipFailure = nil
        logReturn.severalDevices = []
        if record != nil { logReturn.found = nil }
        if eligibleMembership?.log != record?.logID || eligibleMembership?.join != record?.joinID {
          eligibleMembership = nil
        }
      }
    }
  }
  var recordedUser: UUID?
  var scannedCode: LogKeyCode?
  /// Why the last code can't be used.
  var codeRefusal = CaregiverFlow.unusableInviteMessage
  /// What is left to say about the change to encrypted logs.
  var sharingSwitch: SharingSwitch?
  private var needsRefresh = false
  @ObservationIgnored private var currentOperation: Task<Void, any Error>?
  @ObservationIgnored private var stepFailed = false
  var checkingMembership = false
  var membershipFailure: MembershipFailure?
  private(set) var revision: UInt = 0
  var eligibleMembership: LiveMembership? {
    willSet { if newValue != eligibleMembership { invalidateUndo() } }
  }
  var unreadableWidgetUser: UUID?
  var disconnectingUser: UUID?
  var endedMembership: LiveMembership?
  var invite: MembershipInvite?
  /// The text of the code for a new iPhone. It holds the key, so it's never saved or sent.
  var keyCode: String?
  var isOwner = false
  var roster: [RosterEntry]?
  var sharingEnded = false
  var logReturn = LogReturn()
  var page = Page.opening
  private(set) var busy = false
  var message: String?
  @ObservationIgnored var invalidateUndo: () -> Void = {}
  init(
    account: any AccountService, client: MembershipClient?, directory: URL, project: String,
    realJournal: Journal, recoveryKey: @escaping RecoveryKey,
    prepareSharing: @escaping PrepareSharing = { try await $0.prepareSharing() },
    refreshJournal: @escaping () async -> Void = {}, stopSync: @escaping () async -> Void = {}
  ) {
    self.account = account
    self.client = client
    self.directory = directory
    self.project = project
    self.recoveryKey = recoveryKey
    self.realJournal = realJournal
    self.prepareSharing = prepareSharing
    self.refreshJournal = refreshJournal
    self.stopSync = stopSync
  }

  var currentUser: UUID? { !account.isErasing && account.state == .signedIn ? client?.userID : nil }
  var accountChanged: Bool { recordedUser != nil && recordedUser != currentUser }
  var available: Bool { client != nil }

  func refresh() async {
    if accountChanged {
      reset()
    }

    if busy {
      needsRefresh = true
      return
    }
    guard currentUser != nil else {
      // A session can also disappear by itself. Entries logged from now on need a new answer.
      if account.state == .signedOut { await endSharingHere() }
      if case .opening = page { page = .home }
      return
    }
    await runMembershipCheck {
      let scope = try self.scope()
      try await self.selectedJournal().stopSharing(except: scope.user)
      try self.check(scope)
      try await self.leaveReadableLogs(scope)
      do {
        _ = try scope.file.read()
        self.unreadableWidgetUser = nil
      } catch {
        self.unreadableWidgetUser = scope.user
        self.eligibleMembership = nil
        throw error
      }
      if try self.needsEndCleanup(scope) {
        if let cached = try scope.file.read() {
          try await self.endSharing(scope, cached)
          return
        } else {
          self.sharingEnded = true
          if case .opening = self.page { self.page = .ended }
        }
      }
      if try await self.resumeReturn(scope) { return }
      let id = try await self.selectedJournal().sharingCaregiverID()
      try self.check(scope)
      if let id {
        let key = self.recoveryKey(id, scope.user, self.project)
        if try await self.restore(scope, nonce: key) { return }
      }
      if case .checkingInvite = self.page, let code = self.scannedCode {
        try await self.open(code, scope)
      } else {
        try await self.openHome(scope)
      }
    }
  }

  func restoreAfterExit(_ scope: Scope) async throws {
    guard let marker = try await selectedJournal().sharingCaregiverID() else {
      throw MembershipError.unavailable
    }
    try check(scope)
    let key = recoveryKey(marker, scope.user, project)
    if try await finishReturnExit(scope, key: key) { return }
    guard try await restore(scope, nonce: key, checkingExit: true) else {
      throw MembershipError.unavailable
    }
  }

  /// The server may have started or joined a log before this phone heard back. An answer given
  /// before never counts for another membership.
  func restore(
    _ scope: Scope, nonce: UUID, checkingExit: Bool = false
  ) async throws -> Bool {
    let cached = try scope.file.read()
    if let cached, eligibleMembership == nil {
      try await resumeMembership(scope, cached)
    }
    let found = try await scope.client.recoverLog(nonce: nonce)
    try check(scope)
    guard let found else {
      if let old = cached ?? record {
        try await verifyEnded(scope, old)
        try check(scope)
        try await endSharing(scope, old)
        return true
      }
      return false
    }
    let same = cached.map {
      $0.logID == found.logID && $0.joinID == found.caregiverID && $0.keyCheck == found.keyCheck
        && eligibleMembership == binding(scope, $0)
    }
    if let cached, same == true {
      record = cached
      sharingEnded = false
      scannedCode = nil
      try await showStatus(scope, cached, checkingExit: checkingExit)
      return true
    }
    // The journal has no answer for this membership: an older version ran, or a backup came back.
    eligibleMembership = nil
    roster = nil
    invite = nil
    keyCode = nil
    if cached != nil { try scope.file.clear() }
    try save(
      PendingLogReturn(
        logID: found.logID, keyCheck: found.keyCheck, joinID: found.caregiverID, byCode: true),
      scope)
    try await load(scope, accepting: false)
    return true
  }
}

extension CaregiverFlow {
  func scope() throws -> Scope {
    guard let user = currentUser, let client,
      recordedUser == nil || recordedUser == user
    else { throw MembershipError.forbidden }
    recordedUser = user
    return try Scope(
      user: user, client: client.pinned(to: user),
      file: CaregiverMembershipFile(directory: directory, project: project, userID: user))
  }

  func selectedJournal() -> Journal { realJournal }

  func reset() {
    forgetReturn()
    membershipFailure = nil
    eligibleMembership = nil
    record = nil
    recordedUser = nil
    isOwner = false
    roster = nil
    sharingEnded = false
    sharingSwitch = nil
    invite = nil
    keyCode = nil
    scannedCode = nil
    message = nil
    page = .opening
  }

  func drainForErase() async {
    revision &+= 1
    busy = true
    eligibleMembership = nil
    let task = currentOperation
    currentOperation = nil
    task?.cancel()
    _ = await task?.result
    busy = false
    needsRefresh = false
    reset()
    page = .home
  }

  /// Once nothing else runs. What the person did meanwhile isn't lost.
  func settled() async {
    while busy, !Task.isCancelled {
      if let currentOperation { _ = await currentOperation.result }
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private func endSharingHere() async {
    do { try await selectedJournal().stopSharing() } catch { Report.problem(.endSharing, error) }
  }

  /// A failure that `run` doesn't see: its operation says what to do about it and returns.
  func fails(_ step: ReportProblem, _ error: any Error) {
    stepFailed = true
    Report.problem(step, error)
  }

  /// - Parameter step: How reports name it.
  func run(
    _ failure: String, as step: ReportProblem = .updateSharing,
    _ operation: @escaping @MainActor () async throws -> Void
  ) async {
    guard !busy, !account.isErasing else { return }
    revision &+= 1
    busy = true
    message = nil
    stepFailed = false
    let task = Task {
      try Task.checkCancellation()
      try await operation()
    }
    currentOperation = task
    let result = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      task.cancel()
    }
    guard currentOperation == task else { return }
    switch result {
    case .success:
      if !stepFailed, let word = ReportWord(sharing: step) {
        Report.note(.sharing, [.sharing: word, .result: .done])
      }
    case .failure(is CancellationError):
      message = "Canceled."
    case .failure(let error):
      Report.problem(step, error)
      if let refusal = Self.codeRefusal(error) {
        reject(refusal)
      } else {
        if let recordedUser, recordedUser != currentUser { reset() }
        message = Self.explanation(error) ?? failure
      }
    }
    currentOperation = nil
    busy = false
    if needsRefresh {
      needsRefresh = false
      await refresh()
    }
  }
}
