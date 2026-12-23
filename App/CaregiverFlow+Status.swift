import Core
import Foundation

extension CaregiverFlow {
  enum MembershipFailure: Equatable {
    case check(SyncFailure)
    case offlineRoster

    var offline: Bool { self == .offlineRoster || self == .check(.offline) }
  }

  var sharingRoster: [SharingStatus.Member]? {
    guard !accountChanged else { return nil }
    return roster?.map {
      .init(displayName: $0.displayName, isSelf: $0.isSelf, isOwner: $0.role == .owner)
    }
  }

  func sharingStatus(live: PracticeLiveSync) -> SharingStatus {
    SharingStatus(
      phase: sharingPhase, roster: sharingRoster, diagnostics: live.diagnostics(for: self),
      failure: membershipFailure == .offlineRoster ? .offline : nil)
  }

  var sharingPhase: SharingStatus.Phase {
    guard account.state == .signedIn else { return .notEnrolled }
    guard let user = currentUser, disconnectingUser != user, !accountChanged else {
      return .opening
    }
    if SyncPolicy.realDataEnabled, unreadableWidgetUser == user { return .opening }
    if let record {
      let current = LiveMembership(user: user, log: record.logID, join: record.joinID)
      if current == endedMembership { return .ended }
    }
    if let membershipFailure {
      if membershipFailure == .offlineRoster, liveMembership != nil { return .active }
      return .checkFailed
    }
    if sharingEnded { return .ended }
    if case .opening = page { return .opening }
    guard recordedUser == user else { return .opening }
    guard let record else { return busy ? .opening : .notEnrolled }
    if !record.completed, SyncPolicy.realDataEnabled || record.wasOwner != true {
      return .redeemedUnresolved
    }
    return eligibleMembership != nil ? .active : .checkFailed
  }

  func retrySharing(live: PracticeLiveSync) async {
    switch sharingStatus(live: live).retry {
    case .membership, .roster: await checkMembership()
    case .pass:
      if membershipFailure != nil { await checkMembership() }
      if live.diagnostics(for: self) != nil { await live.retry() }
    case nil: break
    }
  }

  func runMembershipCheck(
    _ failure: String = "Couldn’t check sharing. Try refreshing.",
    _ operation: @escaping @MainActor () async throws -> Void
  ) async {
    let user = currentUser
    await run(failure) {
      do {
        try await operation()
        if self.record == nil { self.membershipFailure = nil }
      } catch MembershipError.invalidInvite {
        throw MembershipError.invalidInvite
      } catch MembershipError.invalidName {
        throw MembershipError.invalidName
      } catch {
        if self.currentUser == user {
          let failure = SyncFailure.classify(error)
          // A cached enrollment can open offline before the first server reply.
          if failure == .offline, case .opening = self.page, self.liveMembership != nil {
            self.membershipFailure = .offlineRoster
          } else {
            self.membershipFailure = .check(failure)
          }
        }
        throw error
      }
    }
  }
}
