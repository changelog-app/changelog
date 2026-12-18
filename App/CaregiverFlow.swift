import Core
import Foundation
import Observation

@MainActor @Observable
final class CaregiverFlow {
  enum Page {
    case opening, home, create, join, owner, waiting
    case choice(JoinSummary)
    case resuming(JoinChoice)
    case joined(count: Int, conflicts: Int?)
  }

  struct Scope {
    let user: UUID
    let client: any MembershipClient
    let file: CaregiverMembershipFile
  }

  let account: any AccountService
  private let directory: URL
  private let project: String
  private let recoveryKey: (UUID, UUID, String) -> UUID
  private let realJournal: Journal
  private let refreshJournal: () async -> Void
  typealias PrepareSharing = @Sendable (Journal) async throws -> UUID
  private let prepareSharing: PrepareSharing
  private let client: (any MembershipClient)?
  private var journal: Journal?
  private var record: CaregiverMembershipRecord?
  private var recordedUser: UUID?
  private var scannedCode: String?
  private var needsRefresh = false
  var eligibleMembership: LiveMembership?
  var disconnectingUser: UUID?
  private(set) var invite: MembershipInvite?
  private(set) var requests: [PendingCaregiver] = []
  private(set) var page = Page.opening
  private(set) var busy = false
  private(set) var message: String?

  init(
    account: any AccountService, client: (any MembershipClient)?, directory: URL, project: String,
    realJournal: Journal, recoveryKey: @escaping (UUID, UUID, String) -> UUID,
    prepareSharing: @escaping PrepareSharing = { try await $0.prepareSharing() },
    refreshJournal: @escaping () async -> Void = {}
  ) {
    self.account = account
    self.client = client
    self.directory = directory
    self.project = project
    self.recoveryKey = recoveryKey
    self.realJournal = realJournal
    self.prepareSharing = prepareSharing
    self.refreshJournal = refreshJournal
  }

  var currentUser: UUID? { account.state == .signedIn ? client?.userID : nil }
  var accountChanged: Bool { recordedUser != nil && recordedUser != currentUser }
  var available: Bool { client != nil }

  func startCreate() {
    guard !busy else { return }
    scannedCode = nil
    message = nil
    page = .create
  }

  func scan(_ value: String) {
    guard case .home = page else {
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

  func cancelProfile() {
    scannedCode = nil
    message = nil
    page = .home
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
      if self.record != nil { self.page = .opening }
      let scope = try self.scope()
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
      if cached != nil || record != nil {
        if cached != nil { try scope.file.clear() }
        reset()
        page = .home
        message = "You’re not a member of this log. Ask your partner for a new invite."
      }
      return false
    }
    let value: CaregiverMembershipRecord
    if let cached, cached.logID == membership.logID, cached.joinID == membership.joinID {
      value = cached
    } else {
      eligibleMembership = nil
      requests = []
      invite = nil
      value = CaregiverMembershipRecord(logID: membership.logID, joinID: membership.joinID)
      try scope.file.write(value)
    }
    record = value
    scannedCode = nil
    try await showStatus(scope, value)
    return true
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

  func decide(_ member: PendingCaregiver, approve: Bool) async {
    await run("Couldn’t update the request. Refresh to check it.") {
      let scope = try self.scope()
      guard case .owner = self.page, let record = self.record else {
        throw MembershipError.forbidden
      }
      if approve {
        try await scope.client.approve(logID: record.logID, userID: member.id)
      } else {
        try await scope.client.decline(logID: record.logID, userID: member.id)
      }
      try self.check(scope)
      try await self.showStatus(scope, record)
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
      guard try await scope.client.myStatus(logID: record.logID) == .active else {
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
    guard !SyncPolicy.realDataEnabled, currentUser != nil, liveMembership == nil,
      !busy, record == nil, !accountChanged
    else { return }
    let scope = try scope()
    if let cached = try scope.file.read() { try await resumePractice(scope, cached) }
  }

  private func showStatus(_ scope: Scope, _ record: CaregiverMembershipRecord) async throws {
    let status = try await scope.client.myStatus(logID: record.logID)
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
      let members = try await scope.client.pendingMembers(logID: record.logID)
      try check(scope)
      requests = members
      if !members.isEmpty { invite = nil }
      page = .owner
    case .pending:
      eligibleMembership = nil
      page = .waiting
    case .active: try await showActive(scope, record)
    case .removed:
      try scope.file.clear()
      reset()
      page = .home
      message = "You’re not a member of this log. Ask your partner for a new invite."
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

  private func scope() throws -> Scope {
    guard let user = currentUser, let client,
      recordedUser == nil || recordedUser == user
    else { throw MembershipError.forbidden }
    recordedUser = user
    return try Scope(
      user: user, client: client.pinned(to: user),
      file: CaregiverMembershipFile(directory: directory, project: project, userID: user))
  }

  func check(_ scope: Scope) throws {
    try Task.checkCancellation()
    guard scope.user == currentUser, scope.user == scope.client.userID else {
      throw MembershipError.forbidden
    }
  }

  func selectedJournal() throws -> Journal {
    if let journal { return journal }
    let result = try SharingJournal.select(
      directory: directory, realJournal: realJournal)
    journal = result
    return result
  }

  private func reset() {
    eligibleMembership = nil
    record = nil
    recordedUser = nil
    requests = []
    invite = nil
    scannedCode = nil
    message = nil
    page = .opening
  }

  private func run(_ failure: String, _ operation: () async throws -> Void) async {
    guard !busy else { return }
    busy = true
    message = nil
    do {
      try await operation()
    } catch is CancellationError {
      message = "Canceled."
    } catch MembershipError.invalidInvite {
      cancelProfile()
      message = "This invite can’t be used. Ask your partner for a new code."
    } catch {
      if let recordedUser, recordedUser != currentUser { reset() }
      message = failure
    }
    busy = false
    if needsRefresh {
      needsRefresh = false
      await refresh()
    }
  }
}
