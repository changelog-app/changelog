import Core
import Foundation

/// A new start for someone whose log no iPhone can read anymore. That ends the old log, or leaves it.
///
/// Nothing about it is saved: after a launch the phone only looks at what the server has.
extension CaregiverFlow {
  struct GiveUp: Equatable {
    let log: KeyWait
    /// Then the log ends for everyone.
    let owns: Bool
  }

  private enum Stop: Error { case keyArrived, keyUnreadable }

  /// - Returns: What to confirm. Nil: nothing to give up, or the page says why not now.
  func askGiveUp(_ log: KeyWait) async -> GiveUp? {
    var question: GiveUp?
    let failure = await attempt(log) { scope in
      try self.requireNoKey(scope, log)
      let status = try await scope.client.status(of: log.id)
      try self.check(scope)
      switch status {
      case .owner: question = GiveUp(log: log, owns: true)
      case .active: question = GiveUp(log: log, owns: false)
      case .none: try await self.leaveBehind(scope)
      case .pending: throw MembershipError.unavailable
      }
    }
    if let failure { await explain(failure, log) }
    return question
  }

  enum GiveUpResult: Equatable {
    /// Create is open.
    case done
    /// The role changed since the question.
    case asks(GiveUp)
    case stopped
  }

  func giveUp(_ confirmed: GiveUp) async -> GiveUpResult {
    let log = confirmed.log
    var (sent, done) = (false, false)
    let failure = await attempt(log) { scope in
      _ = try await scope.client.membership().giveUp(log.id, owns: confirmed.owns) {
        try self.check(scope)
        guard self.isWaiting(log) else { throw MembershipError.forbidden }
        try self.requireNoKey(scope, log)
        sent = true
      }
      try self.check(scope)
      try await self.leaveBehind(scope)
      done = true
    }
    if done {
      startCreate()
      return .done
    }
    if case LogMembership.Failure.roleChanged? = failure, let question = await askGiveUp(log) {
      return .asks(question)
    }
    if sent {
      if isWaiting(log) { say(SharingTexts.giveUpUnsure, about: log) }
      await refresh()
    } else if let failure {
      await explain(failure, log)
    }
    return .stopped
  }

  /// - Returns: What went wrong. Nil also if it never began or was canceled.
  private func attempt(
    _ log: KeyWait, _ step: @escaping @MainActor (Scope) async throws -> Void
  ) async -> (any Error)? {
    await settled()
    guard isWaiting(log) else { return nil }
    logReturn.notice = nil
    var failure: (any Error)?
    await run("Couldn’t update sharing. Refresh to check it.") {
      let scope = try self.scope()
      do { try await step(scope) } catch {
        if !(error is Stop) { Report.problem(.endSharing, error) }
        try self.check(scope)
        failure = error
      }
    }
    return failure
  }

  private func requireNoKey(_ scope: Scope, _ log: KeyWait) throws {
    switch scope.client.keyState(of: log.id, check: log.keyCheck) {
    case .here: throw Stop.keyArrived
    case .unreadable: throw Stop.keyUnreadable
    case .missing: break
    }
  }

  /// The server no longer has the log for this account. Every entry stays here.
  private func leaveBehind(_ scope: Scope) async throws {
    if let record { try await endSharing(scope, record) } else { try await dropReturn(scope) }
  }

  private func explain(_ failure: any Error, _ log: KeyWait) async {
    switch failure {
    case Stop.keyArrived: await lookForKey()
    case Stop.keyUnreadable: say(SharingTexts.keyUnreadable, about: log)
    default: say(SharingTexts.giveUpFailed, about: log)
    }
  }
}
