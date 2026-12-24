import Core
import Foundation

extension CaregiverFlow {
  func startCreate() {
    guard !busy, record == nil, membershipFailure == nil else { return }
    scannedCode = nil
    message = nil
    page = .create
  }

  /// Create also uploads what other people logged here in an earlier shared log. If this phone
  /// can't tell, say so.
  func uploadsOthers() async -> Bool {
    (try? await selectedJournal().joinSummary())?.includesOthers ?? true
  }

  func scan(_ value: String) async {
    guard canScan, record == nil else {
      message = "This scan wasn’t used because your sharing status changed."
      return
    }
    guard MembershipInvite.validCode(value) else {
      rejectInvite()
      return
    }
    scannedCode = value
    message = nil
    page = .checkingInvite
    await refresh()
  }

  private var canScan: Bool {
    switch page {
    case .home, .ended, .unusableInvite: true
    default: false
    }
  }

  func rejectInvite() {
    scannedCode = nil
    page = .unusableInvite
    message = Self.unusableInviteMessage
  }

  static let unusableInviteMessage = "This invite can’t be used. Ask your partner for a new code."

  func cancelProfile() {
    scannedCode = nil
    message = nil
    page = sharingEnded ? .ended : .home
  }
}
