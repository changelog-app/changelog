import Core
import Foundation

/// A log this account is in, while its key isn't on this phone.
struct KeyWait: Equatable, Identifiable {
  let user: UUID
  let id: UUID
  let keyCheck: Data
}

struct KeyNotice: Equatable {
  let log: UUID
  let text: String
}

/// The code for a new iPhone. Any phone in the log can show one, and nothing is sent for it.
extension CaregiverFlow {
  func showKeyCode() {
    guard !busy, holdsLog, liveMembership != nil, let record, let scope = try? scope() else {
      return
    }
    message = nil
    do {
      let key = try scope.client.key(of: record.logID, check: record.keyCheck)
      invite = nil
      keyCode = LogKeyCode(key: key.key).text
    } catch {
      message =
        SyncFailure.reason(error) == .keyNotReadable
        ? SharingTexts.keyUnreadable : Self.lostKeyMessage
    }
  }

  func hideKeyCode() { keyCode = nil }

  /// Both codes hold the key, and iOS keeps a picture of the page for the app switcher.
  func coversCode(active: Bool) -> Bool { !active && (invite != nil || keyCode != nil) }

  /// Create is open.
  var startsNewLog: Bool {
    if case .create = page { true } else { false }
  }

  /// This phone is in a shared log.
  var holdsLog: Bool {
    switch page {
    case .joined, .owner: true
    default: false
    }
  }
}

/// A phone that waits for its log's key: it looks in its own Keychain, or someone scans a code.
extension CaregiverFlow {
  func keyWait(for log: AccountLog) -> KeyWait? {
    currentUser.map { KeyWait(user: $0, id: log.id, keyCheck: log.keyCheck) }
  }

  /// For a phone that lost the key while sharing.
  var sharingKeyWait: KeyWait? {
    guard let member = liveMembership, let record, record.logID == member.log else { return nil }
    return KeyWait(user: member.user, id: record.logID, keyCheck: record.keyCheck)
  }

  /// Loading paused because the key isn't here, or can't be read yet.
  var waitsForKey: Bool {
    logReturn.phase == .paused
      && (logReturn.problem == .keyMissing || logReturn.problem == .keyNotReadable)
  }

  func isWaiting(_ log: KeyWait) -> Bool {
    guard log.user == currentUser, !accountChanged, disconnectingUser != log.user else {
      return false
    }
    if record != nil { return sharingKeyWait == log }
    if logReturn.phase == .paused { return logReturn.waiting == log }
    return offeredLogs.contains { $0.key == .missing && keyWait(for: $0) == log }
  }

  /// The server tells it without the key. Nil: not known now.
  func otherCaregivers(in log: KeyWait) -> Int? {
    if record != nil { return roster.map { $0.filter { !$0.isSelf }.count } }
    return logReturn.found?.first { $0.id == log.id }?.log.others.count
  }

  /// Looks only in this phone's Keychain. A key that fits goes on with what the person chose
  /// before. Nothing chosen yet: it's only offered.
  func lookForKey() async {
    guard !busy, !account.isErasing, !accountChanged, disconnectingUser == nil,
      let scope = try? scope()
    else { return }
    if let log = sharingKeyWait {
      guard message != Self.keyArrived,
        scope.client.keyState(of: log.id, check: log.keyCheck) == .here
      else { return }
      await goOnWithKey()
    } else if record == nil, logReturn.phase == .paused, let log = logReturn.waiting {
      guard waitsForKey else { return }
      switch scope.client.keyState(of: log.id, check: log.keyCheck) {
      case .here: await continueReturn(saying: "\(Self.keyArrived) Loading your shared log…")
      case .missing: logReturn.problem = .keyMissing
      case .unreadable: break
      }
    } else if let found = logReturn.found {
      let now = found.map { scope.client.seen($0.log) }
      if now != found { show(now) }
    }
  }

  static let keyArrived = "The key is on this iPhone."

  func show(_ found: [AccountLog]) {
    let old = logReturn.found ?? []
    logReturn.found = found
    let arrived = found.filter { log in
      log.key == .here && old.contains { $0.id == log.id && $0.key != .here }
    }
    guard !arrived.isEmpty, logReturn.phase == nil else { return }
    if arrived.contains(where: { $0.id == logReturn.notice?.log }) { logReturn.notice = nil }
    announce("\(Self.keyArrived) You can use your log now.")
  }

  /// This phone shares already.
  func goOnWithKey() async {
    guard !logReturn.goesOn else { return }
    logReturn.goesOn = true
    defer { logReturn.goesOn = false }
    logReturn.notice = nil
    await retrySync()
    await checkMembership()
    message = Self.keyArrived
  }

  /// Takes only the key of the log the scanner was opened for. An invite in the code stays unused,
  /// and any other code changes nothing but the text.
  func scan(_ text: String, for log: KeyWait) async {
    await settled()
    guard log.user == currentUser else { return }
    guard isWaiting(log) else {
      let hasLog = record?.logID == log.id || offeredLogs.contains { $0.id == log.id }
      if !hasLog { message = Self.unusedScanMessage }
      return
    }
    let code: LogKeyCode
    do { code = try LogKeyCode(text: text) } catch {
      Report.problem(.takeKey, error)
      return say(Self.refusal(of: error), about: log)
    }
    guard code.key.logID == log.id, code.key.check == log.keyCheck else {
      return say(Self.codeMessage, about: log)
    }
    logReturn.notice = nil
    var refusal: String?
    let sharing = record != nil
    await run(Self.returnFailure, as: .loadSharedLog) {
      let scope = try self.scope()
      guard self.isWaiting(log) else { throw MembershipError.forbidden }
      do { try self.save(code, of: log.id, check: log.keyCheck, scope) } catch {
        Report.problem(.takeKey, error)
        refusal = Self.explanation(error)
        return
      }
      guard !sharing else { return }
      self.startLoading()
      if try scope.file.readReturn() == nil {
        try self.save(PendingLogReturn(logID: log.id, keyCheck: log.keyCheck), scope)
      }
      try await self.load(scope, accepting: true)
    }
    settle()
    if let refusal { return say(refusal, about: log) }
    if sharing, message == nil { await goOnWithKey() }
  }

  func say(_ text: String, about log: KeyWait) {
    logReturn.notice = KeyNotice(log: log.id, text: text)
    announce(text)
  }
}
