import Core

extension CaregiverFlow {
  var widgetSelectionUnresolved: Bool {
    guard liveMembership == nil, account.state == .signedIn else { return false }
    guard let user = currentUser else { return !account.isErasing }
    guard disconnectingUser != user, !sharingEnded else { return false }
    if busy || accountChanged || unreadableWidgetUser == user { return true }
    switch page {
    case .opening, .owner, .joined: return true
    default: return false
    }
  }

  /// Restore offline eligibility for a silent launch. Transport still verifies server enrollment.
  func restoreForPush() async throws {
    guard !SyncPolicy.realDataEnabled, let user = currentUser, disconnectingUser != user,
      liveMembership == nil, !busy, record == nil, !sharingEnded, !accountChanged
    else { return }
    do {
      let scope = try scope()
      if let cached = try scope.file.read() { try await resumePractice(scope, cached) }
      if currentUser == user { unreadableWidgetUser = nil }
    } catch {
      if currentUser == user { unreadableWidgetUser = user }
      throw error
    }
  }
}
