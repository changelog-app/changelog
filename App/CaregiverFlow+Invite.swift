import Foundation

extension MembershipInvite {
  static func label(seconds: Int) -> String {
    let duration =
      switch seconds {
      case ..<60: "less than a minute"
      case 60: "1 minute"
      default: "\((seconds + 59) / 60) minutes"
      }
    return "One-use invite code for your partner, expires in \(duration)"
  }
}

extension CaregiverFlow {
  func watchInvite(_ shown: MembershipInvite, resuming: Bool) async {
    var immediate = resuming
    while !Task.isCancelled, invite == shown, case .owner = page {
      let remaining = shown.expiresAt.timeIntervalSinceNow
      if !immediate, remaining > 0 {
        do { try await Task.sleep(for: .seconds(min(5, remaining))) } catch { return }
      }
      guard !Task.isCancelled, invite == shown, case .owner = page else { return }
      if busy || checkingMembership {
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        immediate = true
        continue
      }
      // A request started before expiry can miss a last-second join.
      let finalCheck = shown.expiresAt <= .now
      await checkMembership()
      if finalCheck { return }
      immediate = false
    }
  }
}
