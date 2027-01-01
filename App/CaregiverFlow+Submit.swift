import Core
import Foundation

/// Starting a log or joining one. Both ask the server first, so a lost answer costs only a retry.
extension CaregiverFlow {
  static let codeMessage = "This code doesn’t fit. Show a new one on the other iPhone."
  static let lostKeyMessage =
    "This iPhone lost the key to your log. Scan a code from another iPhone in the log. "
    + "Until then new entries stay here. Afterwards they’re sent."
  static let updateMessage =
    "Update Changelog to keep sharing. New entries stay on this iPhone until then."

  func submit(name: String, details answer: BirthDetailsAnswer? = nil) async {
    if membershipFailure != nil {
      await refresh()
      return
    }
    await runMembershipCheck("Couldn’t set up sharing. Your entries are safe on this iPhone.") {
      let scope = try self.scope()
      guard try scope.file.read() == nil, try scope.file.readReturn() == nil, self.record == nil
      else { throw MembershipError.forbidden }
      let marker: UUID
      do {
        marker = try await self.prepareSharing(self.selectedJournal())
      } catch JournalError.verificationFailed {
        self.message = "Couldn’t verify the journal update. Sharing hasn’t started. Try again."
        return
      }
      try self.check(scope)
      let nonce = self.recoveryKey(marker, scope.user, self.project)
      let membership = try scope.client.membership()
      let entered: LogMembership.Entered
      var details: BirthDetailsDecision?
      switch self.page {
      case .create:
        guard LogName.checked(name) != nil else { throw MembershipError.invalidName }
        details = try await self.decideDetails(answer, name: name, scope)
        guard details != nil else { return }
        entered = try await membership.start(name: name, nonce: nonce)
      case .join:
        guard let code = self.scannedCode else { throw MembershipError.invalidInvite }
        entered = try await membership.join(code, name: name, nonce: nonce)
      default:
        throw MembershipError.forbidden
      }
      try self.check(scope)
      let log = entered.log
      self.scannedCode = nil
      if let details {
        let value = CaregiverMembershipRecord(
          logID: log.logID, joinID: log.caregiverID, keyCheck: log.keyCheck)
        try await self.keepDetails(details, value, scope)
      }
      try self.save(
        PendingLogReturn(
          logID: log.logID, keyCheck: log.keyCheck, joinID: log.caregiverID, byCode: true,
          created: details == nil ? nil : true), scope)
      try await self.load(scope, accepting: false)
    }
  }

  /// Why a code can't be used, if the code is the problem.
  static func codeRefusal(_ error: any Error) -> String? {
    switch error {
    case MembershipError.invalidInvite, LogMembership.Failure.request(.invalidInvite):
      unusableInviteMessage
    case LogMembership.Failure.codeDoesNotFit: codeMessage
    case LogMembership.Failure.codeWithoutInvite: SharingTexts.codeWithoutInvite
    case LogMembership.Failure.inAnotherLog:
      "This iPhone is already in another shared log. Leave that one first."
    default: nil
    }
  }

  static func explanation(_ error: any Error) -> String? {
    switch error {
    case LogMembership.Failure.keyNotSaved:
      "Couldn’t save the key on this iPhone. Sharing hasn’t started."
    case LogMembership.Failure.catchUpFailed:
      "Couldn’t load what’s new in the log, so nothing was deleted. Try again."
    default:
      switch SyncFailure.reason(error) {
      case .keyMissing: lostKeyMessage
      case .needsUpdate: updateMessage
      case .limitReached: "The sync server’s limit is reached. Try again later."
      default: nil
      }
    }
  }

  /// The person's own doing, so no reason to doubt the membership.
  static func isAboutInput(_ error: any Error) -> Bool {
    if codeRefusal(error) != nil { return true }
    return switch error {
    case MembershipError.invalidName, LogMembership.Failure.invalidName,
      LogMembership.Failure.keyNotSaved:
      true
    default: false
    }
  }
}
