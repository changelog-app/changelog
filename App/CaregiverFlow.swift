import Core
import Foundation
import Observation

@MainActor @Observable
final class CaregiverFlow {
  enum Page {
    case opening, home, create, checkingInvite, unusableInvite, owner, ended
    case join(String?)
    case choice(JoinSummary)
    case resuming(JoinChoice)
    case joined(conflicts: Int?)
  }

  let account: any AccountService
  private let directory: URL
  private let project: String
  private let recoveryKey: (UUID, UUID, String) -> UUID
  private let realJournal: Journal
  let refreshJournal: () async -> Void
  let stopSync: () async -> Void
  typealias PrepareSharing = @Sendable (Journal) async throws -> UUID
  private let prepareSharing: PrepareSharing
  private let client: (any MembershipClient)?
  var record: CaregiverMembershipRecord? {
    didSet {
      if oldValue?.logID != record?.logID || oldValue?.joinID != record?.joinID {
        invalidateUndo()
        revision &+= 1
        roster = nil
        invite = nil
        membershipFailure = nil
        if eligibleMembership?.log != record?.logID || eligibleMembership?.join != record?.joinID {
          eligibleMembership = nil
        }
      }
    }
  }
  var recordedUser: UUID?
  var scannedCode: String?
  private var needsRefresh = false
  @ObservationIgnored private var currentOperation: Task<Void, any Error>?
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
  var isOwner = false
  var roster: [RosterEntry]?
  var sharingEnded = false
  var enrollment: UUID? { record?.joinID }
  var page = Page.opening
  private(set) var busy = false
  var message: String?
  @ObservationIgnored var invalidateUndo: () -> Void = {}
  init(
    account: any AccountService, client: (any MembershipClient)?, directory: URL, project: String,
    realJournal: Journal, recoveryKey: @escaping (UUID, UUID, String) -> UUID,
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
      if account.state == .signedOut { try? await selectedJournal().stopSharing() }
      if case .opening = page { page = .home }
      return
    }
    await runMembershipCheck {
      let scope = try self.scope()
      try await self.selectedJournal().stopSharing(except: scope.user)
      try self.check(scope)
      if SyncPolicy.realDataEnabled {
        do {
          _ = try scope.file.read()
          self.unreadableWidgetUser = nil
        } catch {
          self.unreadableWidgetUser = scope.user
          self.eligibleMembership = nil
          throw error
        }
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
      let id = try await self.selectedJournal().sharingCaregiverID()
      try self.check(scope)
      if let id {
        let key = self.recoveryKey(id, scope.user, self.project)
        if try await self.restore(scope, caregiverID: key) { return }
      }
      if case .checkingInvite = self.page, let code = self.scannedCode {
        let name = try await scope.client.inviteMemberName(code: code)
        try self.check(scope)
        self.page = .join(name)
      } else if case .opening = self.page {
        self.page = .home
      }
    }
  }

  func submit(name: String) async {
    if membershipFailure != nil {
      await refresh()
      return
    }
    await runMembershipCheck("Couldn’t set up sharing. Your entries are safe on this iPhone.") {
      let scope = try self.scope()
      guard try scope.file.read() == nil, self.record == nil else {
        throw MembershipError.forbidden
      }
      let journal = try self.selectedJournal()
      let marker: UUID
      do {
        marker = try await self.prepareSharing(journal)
      } catch JournalError.verificationFailed {
        self.message = "Couldn’t verify the journal update. Sharing hasn’t started. Try again."
        return
      }
      try self.check(scope)
      let caregiverID = self.recoveryKey(marker, scope.user, self.project)
      self.sharingEnded = false
      if try await self.restore(scope, caregiverID: caregiverID) { return }
      let id: UUID
      let created: Bool
      switch self.page {
      case .create:
        created = true
        id = try await scope.client.createLog(
          displayName: scope.client.checkedName(name), caregiverID: caregiverID)
      case .join(let existing):
        created = false
        guard let code = self.scannedCode else { throw MembershipError.invalidInvite }
        id = try await scope.client.acceptInvite(
          code: code, displayName: existing ?? scope.client.checkedName(name),
          caregiverID: caregiverID)
      default:
        throw MembershipError.forbidden
      }
      try self.check(scope)
      self.scannedCode = nil
      self.page = .opening
      guard try await self.restore(scope, caregiverID: caregiverID, createdLog: created ? id : nil),
        self.record?.logID == id
      else {
        throw MembershipError.unavailable
      }
    }
  }

  func restoreAfterExit(_ scope: Scope) async throws {
    guard let marker = try await selectedJournal().sharingCaregiverID() else {
      throw MembershipError.unavailable
    }
    try check(scope)
    let key = recoveryKey(marker, scope.user, project)
    guard try await restore(scope, caregiverID: key, checkingExit: true) else {
      throw MembershipError.unavailable
    }
  }

  /// The server may have committed the RPC before the phone received its reply. Never reuse
  /// an old choice just because the user rejoined the same log.
  private func restore(
    _ scope: Scope, caregiverID: UUID, createdLog: UUID? = nil, checkingExit: Bool = false
  ) async throws -> Bool {
    let cached = try scope.file.read()
    if let cached, eligibleMembership == nil {
      try await resumeMembership(scope, cached)
    }
    let membership = try await scope.client.recoverLog(caregiverID: caregiverID)
    try check(scope)
    guard let membership else {
      if let old = cached ?? record {
        try await verifyEnded(scope, old)
        try check(scope)
        try await endSharing(scope, old)
        return true
      }
      return false
    }
    let value: CaregiverMembershipRecord
    if let cached, cached.logID == membership.logID, cached.joinID == membership.joinID {
      value = cached
    } else {
      eligibleMembership = nil
      roster = nil
      invite = nil
      page = .opening
      // Only the creating device can skip the local history choice.
      value = CaregiverMembershipRecord(
        logID: membership.logID, joinID: membership.joinID, wasOwner: createdLog == membership.logID
      )
      try scope.file.clearEnded()
      try scope.file.write(value)
    }
    record = value
    sharingEnded = false
    scannedCode = nil
    if SyncPolicy.realDataEnabled, createdLog == value.logID, cached == nil {
      try await completeCreation(scope, value)
    }
    try await showStatus(scope, value, checkingExit: checkingExit)
    return true
  }
}

extension CaregiverFlow {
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

  func scope() throws -> Scope {
    guard let user = currentUser, let client,
      recordedUser == nil || recordedUser == user
    else { throw MembershipError.forbidden }
    recordedUser = user
    return try Scope(
      user: user, client: client.pinned(to: user),
      file: CaregiverMembershipFile(directory: directory, project: project, userID: user))
  }

  func selectedJournal() throws -> Journal {
    try SharingJournal.select(directory: directory, realJournal: realJournal)
  }

  func reset() {
    membershipFailure = nil
    eligibleMembership = nil
    record = nil
    recordedUser = nil
    isOwner = false
    roster = nil
    sharingEnded = false
    invite = nil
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

  func run(_ failure: String, _ operation: @escaping @MainActor () async throws -> Void) async {
    guard !busy, !account.isErasing else { return }
    revision &+= 1
    busy = true
    message = nil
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
    case .success: break
    case .failure(is CancellationError):
      message = "Canceled."
    case .failure(MembershipError.invalidInvite):
      rejectInvite()
    case .failure:
      if let recordedUser, recordedUser != currentUser { reset() }
      message = failure
    }
    currentOperation = nil
    busy = false
    if needsRefresh {
      needsRefresh = false
      await refresh()
    }
  }
}
