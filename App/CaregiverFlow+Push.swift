import Core
import Foundation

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

  func selectWidgetWithoutLiveMembership(
    in container: URL? = CareWidgetFile.container, normalLaunch: Bool
  ) throws -> Bool {
    guard widgetSelectionUnresolved else {
      return try CareWidgetFile.selectForPublication(
        .real, in: container, normalLaunch: normalLaunch)
    }
    return try CareWidgetFile.selectUnresolvedMember(
      retaining: cachedWidgetMember, in: container, normalLaunch: normalLaunch)
  }

  private var cachedWidgetMember: CareWidgetFile.Member? {
    guard !accountChanged, record == nil,
      let user = currentUser, disconnectingUser != user, unreadableWidgetUser != user,
      let scope = try? scope(), (try? scope.file.hasEnded()) == false,
      let cached = try? scope.file.read(), cached.completed || cached.wasOwner == true,
      binding(scope, cached) != endedMembership
    else { return nil }
    return .init(user: user, log: cached.logID, join: cached.joinID)
  }

  /// Restore offline eligibility for a silent launch. Transport still verifies server enrollment.
  func restoreForPush() async throws {
    guard let user = currentUser, disconnectingUser != user,
      liveMembership == nil, !busy, record == nil, !sharingEnded, !accountChanged
    else { return }
    do {
      try await Report.timed(.restoreSharing) {
        let scope = try scope()
        if let cached = try scope.file.read() { try await resumeMembership(scope, cached) }
      }
      if currentUser == user { unreadableWidgetUser = nil }
    } catch {
      Report.problem(.restoreSharing, error)
      if currentUser == user { unreadableWidgetUser = user }
      throw error
    }
  }
}
