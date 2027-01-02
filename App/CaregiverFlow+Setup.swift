import Core
import Foundation

extension CaregiverFlow {
  func startCreate() {
    guard !busy, record == nil, membershipFailure == nil, logReturn.phase == nil else { return }
    scannedCode = nil
    message = nil
    page = .create
  }

  private var canScan: Bool {
    guard !busy else { return false }
    if record != nil { return !asksHistory }
    if logReturn.phase == .paused { return true }
    return switch page {
    case .home, .ended, .unusableInvite: logReturn.phase == nil
    default: false
    }
  }

  func scan(_ text: String) async {
    guard canScan else {
      message = Self.unusedScanMessage
      return
    }
    let code: LogKeyCode
    do { code = try LogKeyCode(text: text) } catch {
      Report.problem(.takeKey, error)
      return reject(Self.refusal(of: error))
    }
    if let record { return await take(code, for: record) }
    if let pending = pendingReturn { return await take(code, for: pending) }
    scannedCode = code
    message = nil
    page = .checkingInvite
    await refresh()
  }

  static func refusal(of failure: LogKeyCode.Failure) -> String {
    switch failure {
    case .old: "That iPhone has an older version of Changelog. Update it, then show a new code."
    case .newerVersion: updateMessage
    case .wrongLength, .damaged: codeMessage
    }
  }

  /// While this phone is in a log, a wrong code changes nothing but the text.
  func reject(_ text: String) {
    scannedCode = nil
    if record == nil, logReturn.phase == nil {
      codeRefusal = text
      page = .unusableInvite
    }
    message = text
  }

  static let unusedScanMessage =
    "This scan wasn’t used because your sharing status changed."
  static let unusableInviteMessage = "This invite can’t be used. Ask your partner for a new code."

  func cancelProfile() {
    scannedCode = nil
    message = nil
    page = sharingEnded ? .ended : .home
  }
}

/// The key of a log this account is in already. Taking it changes nothing on the server.
extension CaregiverFlow {
  /// Someone in the log needs only the key. An invite in the code stays unused then.
  func open(_ code: LogKeyCode, _ scope: Scope) async throws {
    let entered: LogMembership.Entered
    do {
      entered = try await scope.client.membership().takeKey(from: code)
    } catch LogMembership.Failure.notInLog {
      try check(scope)
      guard let invite = code.invite else { throw LogMembership.Failure.codeWithoutInvite }
      let found = try await scope.client.look(at: invite)
      try check(scope)
      guard (try? found.checked(code.key)) != nil else {
        throw LogMembership.Failure.codeDoesNotFit
      }
      page = .join
      return
    }
    try check(scope)
    try save(
      PendingLogReturn(logID: entered.log.logID, keyCheck: entered.log.keyCheck), scope)
    startLoading()
    try await load(scope, accepting: true)
  }

  /// This phone shares, or did until its key went.
  func take(_ code: LogKeyCode, for record: CaregiverMembershipRecord) async {
    await run("Couldn’t save the key on this iPhone. Try again.", as: .takeKey) {
      let scope = try self.scope()
      try self.save(code, of: record.logID, check: record.keyCheck, scope)
    }
    guard message == nil else { return }
    await goOnWithKey()
  }

  private func take(_ code: LogKeyCode, for pending: PendingLogReturn) async {
    await run(Self.returnFailure, as: .loadSharedLog) {
      let scope = try self.scope()
      try self.save(code, of: pending.logID, check: pending.keyCheck, scope)
      self.startLoading()
      try await self.load(scope, accepting: true)
    }
    settle()
  }

  func save(
    _ code: LogKeyCode, of logID: UUID, check: Data, _ scope: Scope
  ) throws {
    guard code.key.logID == logID, code.key.check == check else {
      throw LogMembership.Failure.codeDoesNotFit
    }
    do { try scope.client.keychain.save(code.key) } catch {
      throw LogMembership.Failure.keyNotSaved
    }
    scope.client.keychain.repairICloud(for: logID, check: check)
  }
}
