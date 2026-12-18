import Core
import Foundation
import Observation

@MainActor @Observable
final class CaregiverFlow {
  enum Page {
    case opening, home, create, join, owner, waiting, ended
    case choice(JoinSummary)
    case resuming(JoinChoice)
    case joined(count: Int, conflicts: Int?)
  }

  let account: any AccountService
  private let directory: URL
  private let project: String
  private let recoveryKey: (UUID, UUID, String) -> UUID
  private let realJournal: Journal
  private let refreshJournal: () async -> Void
  let stopSync: () async -> Void
  typealias PrepareSharing = @Sendable (Journal) async throws -> UUID
  private let prepareSharing: PrepareSharing
  private let client: (any MembershipClient)?
  private var journal: Journal?
  private(set) var record: CaregiverMembershipRecord?
  var recordedUser: UUID?
  private var scannedCode: String?
  private var needsRefresh = false
  @ObservationIgnored private var currentOperation: Task<Void, any Error>?
  var checkingMembership = false
  private(set) var revision: UInt = 0
  var eligibleMembership: LiveMembership?
  var disconnectingUser: UUID?
  var endedMembership: LiveMembership?
  var invite: MembershipInvite?
  var requests: [PendingCaregiver] = []
  var members: [PendingCaregiver] = []
  var sharingEnded = false
  var enrollment: UUID? { record?.joinID }
  var page = Page.opening
  private(set) var busy = false
  var message: String?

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

  func startCreate() {
    guard !busy else { return }
    scannedCode = nil
    message = nil
    page = .create
  }

  func scan(_ value: String) {
    guard canScan else {
      message = "This scan wasn’t used because your sharing status changed."
      return
    }

    guard MembershipInvite.validCode(value) else {
      scannedCode = nil
      message = "This isn't a Changelog invite."
      return
    }
    scannedCode = value
    message = nil
    page = .join
  }

  private var canScan: Bool {
    switch page {
    case .home, .ended: true
    default: false
    }
  }

  func cancelProfile() {
    scannedCode = nil
    message = nil
    page = sharingEnded ? .ended : .home
  }

  func signIn() async {
    await run("Couldn’t sign in. Try again.") { try await self.account.signIn() }
    if currentUser != nil { await refresh() }
  }

  func refresh() async {
    if accountChanged {
      reset()
    }

    if busy {
      needsRefresh = true
      return
    }
    guard currentUser != nil else {
      if case .opening = page { page = .home }
      return
    }
    await run("Couldn’t check sharing. Try refreshing.") {
      let scope = try self.scope()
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
      if case .opening = self.page { self.page = .home }
    }
  }

  func submit(name: String) async {
    await run("Couldn’t set up sharing. Your entries are safe on this iPhone.") {
      let scope = try self.scope()
      let name = try scope.client.checkedName(name)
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
      if try await self.restore(scope, caregiverID: caregiverID) { return }
      let id: UUID
      switch self.page {
      case .create:
        id = try await scope.client.createLog(displayName: name, caregiverID: caregiverID)
      case .join:
        guard let code = self.scannedCode else { throw MembershipError.invalidInvite }
        id = try await scope.client.acceptInvite(
          code: code, displayName: name, caregiverID: caregiverID)
      default:
        throw MembershipError.forbidden
      }
      try self.check(scope)
      self.scannedCode = nil
      self.page = .opening
      guard try await self.restore(scope, caregiverID: caregiverID), self.record?.logID == id else {
        throw MembershipError.unavailable
      }
    }
  }

  /// The server may have committed the RPC before the phone received its reply. Never reuse
  /// an old choice just because the user rejoined the same log.
  private func restore(_ scope: Scope, caregiverID: UUID) async throws -> Bool {
    let cached = try scope.file.read()
    if let cached, eligibleMembership == nil {
      try await resumePractice(scope, cached)
    }
    let membership = try await scope.client.recoverLog(caregiverID: caregiverID)
    try check(scope)
    guard let membership else {
      if let old = cached ?? record {
        guard try await scope.client.membership(logID: old.logID) == .none else {
          throw MembershipError.unavailable
        }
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
      requests = []
      members = []
      invite = nil
      value = CaregiverMembershipRecord(logID: membership.logID, joinID: membership.joinID)
      try scope.file.clearEnded()
      try scope.file.write(value)
    }
    record = value
    sharingEnded = false
    scannedCode = nil
    try await showStatus(scope, value)
    return true
  }
}

extension CaregiverFlow {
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
      guard try await scope.client.membership(logID: record.logID) == .active else {
        throw MembershipError.forbidden
      }
      try self.check(scope)
      record.choice = choice
      try scope.file.write(record)
      self.record = record
      self.page = .resuming(choice)
      let lines = try await scope.client.fetchLines(logID: record.logID)
      try self.check(scope)
      guard let id = try await journal.sharingCaregiverID() else { throw MembershipError.forbidden }
      try self.check(scope)
      let membership = try await scope.client.recoverLog(
        caregiverID: self.recoveryKey(id, scope.user, self.project))
      try self.check(scope)
      guard membership?.joinID == record.joinID, membership?.logID == record.logID else {
        throw MembershipError.forbidden
      }
      let conflicts = try await journal.finishJoin(
        logID: record.logID, joinID: record.joinID, choice: choice, lines: lines)
      try self.check(scope)
      record.completed = true
      try scope.file.write(record)
      self.record = record
      let summary = try await journal.joinSummary()
      try self.check(scope)
      self.page = .joined(count: summary.count, conflicts: conflicts)
      self.enableSync(scope, record)
      if SyncPolicy.realDataEnabled { await self.refreshJournal() }
    }
  }
}

extension CaregiverFlow {
  /// Restore offline eligibility for a silent launch. Transport still verifies server enrollment.
  func restoreForPush() async throws {
    guard !SyncPolicy.realDataEnabled, let user = currentUser, disconnectingUser != user,
      liveMembership == nil, !busy, record == nil, !sharingEnded, !accountChanged
    else { return }
    let scope = try scope()
    if let cached = try scope.file.read() { try await resumePractice(scope, cached) }
  }

  func showStatus(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.membership(logID: record.logID)
    try check(scope)
    switch status {
    case .owner:
      if record.wasOwner != true {
        var saved = record
        saved.wasOwner = true
        try scope.file.write(saved)
        self.record = saved
      }
      enableSync(scope, record)
      try await updateRoster(scope, record)
      page = .owner
    case .pending:
      eligibleMembership = nil
      page = .waiting
    case .active: try await showActive(scope, record)
    case .none:
      try await endSharing(scope, record)
    }
  }

  private func showActive(_ scope: Scope, _ saved: CaregiverMembershipRecord) async throws {
    var value = saved
    let journal = try selectedJournal()
    let receipt = try await journal.joinReceipt(logID: value.logID, joinID: value.joinID)
    try check(scope)
    if let receipt {
      value.choice = receipt.choice
      value.completed = receipt.completed
    } else if saved.completed {
      value.choice = nil
      value.completed = false
    }
    if saved != value { try scope.file.write(value) }
    record = value
    if value.completed {
      enableSync(scope, value)
    } else {
      eligibleMembership = nil
    }
    if !value.completed, let choice = value.choice {
      page = .resuming(choice)
    } else {
      let summary = try await journal.joinSummary()
      try check(scope)
      page =
        value.completed
        ? .joined(count: summary.count, conflicts: receipt?.conflictCount) : .choice(summary)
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
    if let journal { return journal }
    let result = try SharingJournal.select(
      directory: directory, realJournal: realJournal)
    journal = result
    return result
  }

  func reset() {
    eligibleMembership = nil
    record = nil
    recordedUser = nil
    requests = []
    members = []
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
      cancelProfile()
      message = "This invite can’t be used. Ask your partner for a new code."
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
