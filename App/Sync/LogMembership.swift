import Foundation

/// Starting, joining and ending an encrypted log, and taking its key from a code (ADR 0028).
///
/// Nothing is saved about how far a run got: each one asks the server first. So it can stop
/// anywhere, lose any answer and simply run again.
struct LogMembership {
  enum Failure: Error, Equatable {
    case invalidName
    /// The code's key isn't its log's. Its invite wasn't used.
    case codeDoesNotFit
    case codeWithoutInvite
    /// This phone belongs to another log. The invite wasn't used.
    case inAnotherLog
    /// This account isn't in the code's log.
    case notInLog
    case notOwner
    case keyNotSaved
    /// The log is there, but this phone hasn't its key. A code from another phone brings it.
    case keyMissing
    /// Not now, like before the first unlock.
    case keyNotReadable
    /// What is new in the log couldn't be loaded, so nothing was deleted.
    case catchUpFailed
    /// The log or the membership should be gone and isn't.
    case stillThere
    /// The account owns the log now, or no longer does.
    case roleChanged
    case request(LogRequestFailure)
  }

  struct Entered: Equatable {
    let log: EncryptedLog
    let key: CheckedLogKey
  }

  enum Ending { case ended, alreadyGone }

  let requests: EncryptedLogRequests
  let keychain: LogKeychain

  /// - Parameter nonce: The account's recovery nonce on this phone, the same in every run.
  nonisolated(nonsending) func start(name: String, nonce: UUID) async throws -> Entered {
    guard let name = LogName.checked(name) else { throw Failure.invalidName }
    if let log = try await find(nonce) { return try resume(log) }
    let key = LogKey()
    try save(key)
    do {
      let log = try await requests.start(key, name: name, nonce: nonce)
      return entered(log, with: CheckedLogKey(starting: key))
    } catch let refusal as LogRequestFailure {
      // An earlier request may have arrived after the look.
      guard refusal.isRefusal, let log = try await find(nonce) else {
        throw Failure.request(refusal)
      }
      return try resume(log)
    }
  }

  nonisolated(nonsending) func join(
    _ code: LogKeyCode, name: String, nonce: UUID
  ) async throws -> Entered {
    guard let name = LogName.checked(name) else { throw Failure.invalidName }
    guard let invite = code.invite else { throw Failure.codeWithoutInvite }
    if let log = try await find(nonce) { return try resume(log, with: code) }
    do {
      let found = try await requests.look(at: invite)
      let key = try fitting { () throws(LogRequestFailure) in try found.checked(code.key) }
      try save(code.key)
      let log = try await requests.join(key, invite: invite, name: name, nonce: nonce)
      return entered(log, with: key)
    } catch let refusal as LogRequestFailure {
      // An earlier request may have used the invite after the look.
      guard refusal.isRefusal, let log = try await find(nonce) else {
        throw Failure.request(refusal)
      }
      return try resume(log, with: code)
    }
  }

  /// For an account that is in the log already. Changes nothing on the server and leaves an invite
  /// in the code unused.
  nonisolated(nonsending) func takeKey(from code: LogKeyCode) async throws -> Entered {
    let logs = try await asked { try await requests.myLogs() }
    guard let log = logs.first(where: { $0.logID == code.key.logID }) else {
      throw Failure.notInLog
    }
    return try resume(log, with: code)
  }

  /// Deletes the log on the server, for everyone.
  /// - Parameter catchUp: Loads what is new, so that this phone keeps it. If it throws, nothing is
  ///   deleted.
  nonisolated(nonsending) func end(
    _ logID: UUID, catchUp: nonisolated(nonsending) () async throws -> Void
  ) async throws -> Ending {
    switch try await asked({ try await requests.status(of: logID) }) {
    case .removed: return .alreadyGone
    case .active: throw Failure.notOwner
    case .owner: break
    }
    do {
      try await catchUp()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw Failure.catchUpFailed
    }
    return try await sure(logID) { try await requests.deleteLog(logID) }
  }

  /// For a log whose key no phone has anymore: its owner deletes it for everyone, anyone else
  /// leaves it. Loads nothing, because nothing in it can be read.
  /// - Parameter ready: The last look before the request. If it throws, nothing has changed.
  nonisolated(nonsending) func giveUp(
    _ logID: UUID, owns: Bool, ready: nonisolated(nonsending) () async throws -> Void
  ) async throws -> Ending {
    let status = try await asked { try await requests.status(of: logID) }
    if status == .removed { return .alreadyGone }
    guard (status == .owner) == owns else { throw Failure.roleChanged }
    if owns {
      try await ready()
      return try await sure(logID) { try await requests.deleteLog(logID) }
    }
    let logs = try await asked { try await requests.myLogs() }
    guard let own = logs.first(where: { $0.logID == logID }) else { throw Failure.notInLog }
    try await ready()
    return try await sure(logID) {
      try await requests.removeMember(requests.accountID, caregiver: own.caregiverID, from: logID)
    }
  }

  /// - Returns: Once the account has nothing to do with the log anymore.
  nonisolated(nonsending) private func sure(
    _ logID: UUID, after request: nonisolated(nonsending) () async throws -> Void
  ) async throws -> Ending {
    var failure: LogRequestFailure?
    do { try await request() } catch let error as LogRequestFailure { failure = error }
    // Only the server knows whether it's gone, also after a lost answer.
    guard try await asked({ try await requests.status(of: logID) }) == .removed else {
      throw failure.map(Failure.request) ?? .stillThere
    }
    return .ended
  }

  // MARK: Steps

  nonisolated(nonsending) private func find(_ nonce: UUID) async throws -> EncryptedLog? {
    try await asked { try await requests.myLog(nonce: nonce) }
  }

  nonisolated(nonsending) private func asked<Answer>(
    _ request: nonisolated(nonsending) () async throws -> Answer
  ) async throws -> Answer {
    do { return try await request() } catch let failure as LogRequestFailure {
      throw Failure.request(failure)
    }
  }

  /// The log is there from an earlier run, and its key should be here.
  private func resume(_ log: EncryptedLog) throws -> Entered {
    let key: LogKey
    do {
      key = try keychain.read(for: log.logID, check: log.keyCheck)
    } catch .notReadable {
      throw Failure.keyNotReadable
    } catch {
      throw Failure.keyMissing
    }
    // It may have come from iCloud. A log needs its key on this phone.
    guard keychain.look(for: log.logID, check: log.keyCheck).phone == .fits(key) else {
      throw Failure.keyNotSaved
    }
    return entered(log, with: try fitting { () throws(LogRequestFailure) in try log.checked(key) })
  }

  /// The account is in this log, and the code brings its key.
  private func resume(_ log: EncryptedLog, with code: LogKeyCode) throws -> Entered {
    guard log.logID == code.key.logID else { throw Failure.inAnotherLog }
    let key = try fitting { () throws(LogRequestFailure) in try log.checked(code.key) }
    try save(code.key)
    return entered(log, with: key)
  }

  private func fitting(
    _ check: () throws(LogRequestFailure) -> CheckedLogKey
  ) throws(Failure) -> CheckedLogKey {
    do { return try check() } catch { throw .codeDoesNotFit }
  }

  private func save(_ key: LogKey) throws(Failure) {
    do { try keychain.save(key) } catch { throw .keyNotSaved }
  }

  /// Only now is this key surely the log's, so it may go to every device of this person.
  private func entered(_ log: EncryptedLog, with key: CheckedLogKey) -> Entered {
    keychain.repairICloud(for: log.logID, check: log.keyCheck)
    return Entered(log: log, key: key)
  }
}
