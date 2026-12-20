import Core
import Foundation
import Observation

@MainActor @Observable
final class CaregiverFlow {
  enum Page {
    case opening, home, create, checkingInvite, owner, ended
    case join(String?)
    case choice(JoinSummary)
    case resuming(JoinChoice)
    case joined(count: Int, conflicts: Int?)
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
  private var journal: Journal?
  var record: CaregiverMembershipRecord?
  var recordedUser: UUID?
  private var scannedCode: String?
  private var needsRefresh = false
  @ObservationIgnored private var currentOperation: Task<Void, any Error>?
  var checkingMembership = false
  private(set) var revision: UInt = 0
  var eligibleMembership: LiveMembership?
  var unreadableWidgetUser: UUID?
  var disconnectingUser: UUID?
  var endedMembership: LiveMembership?
  var invite: MembershipInvite?
  private(set) var isOwner = false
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

  func scan(_ value: String) async {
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
    page = .checkingInvite
    await refresh()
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
    await run("Couldn’t set up sharing. Your entries are safe on this iPhone.") {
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

  /// The server may have committed the RPC before the phone received its reply. Never reuse
  /// an old choice just because the user rejoined the same log.
  private func restore(
    _ scope: Scope, caregiverID: UUID, createdLog: UUID? = nil
  ) async throws -> Bool {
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
      members = []
      invite = nil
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
    try await showStatus(scope, value)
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

  func showStatus(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.membership(logID: record.logID)
    try check(scope)
    isOwner = status == .owner
    switch status {
    case .owner where record.wasOwner == true:
      enableSync(scope, record)
      try await updateRoster(scope, record)
      page = .owner
    case .pending:
      eligibleMembership = nil
      page = .opening
    case .active, .owner: try await showActive(scope, record)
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
      if isOwner {
        page = .owner
        try await updateRoster(scope, value)
        return
      }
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
    isOwner = false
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
