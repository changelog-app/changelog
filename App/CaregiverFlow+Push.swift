import Core

extension CaregiverFlow {
  /// Restore offline eligibility for a silent launch. Transport still verifies server enrollment.
  func restoreForPush() async throws {
    guard !SyncPolicy.realDataEnabled, let user = currentUser, disconnectingUser != user,
      liveMembership == nil, !busy, record == nil, !sharingEnded, !accountChanged
    else { return }
    let scope = try scope()
    if let cached = try scope.file.read() { try await resumePractice(scope, cached) }
  }
}
