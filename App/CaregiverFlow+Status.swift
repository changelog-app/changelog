import Core
import Foundation

extension CaregiverFlow {
  struct MembershipFailure: Equatable {
    let code: SyncFailure
    var isOfflineRoster = false
    var history: MembershipHistory?

    static func check(_ code: SyncFailure) -> Self { Self(code: code) }
    static let offlineRoster = Self(code: .offline, isOfflineRoster: true)
  }

  struct MembershipHistory: Equatable {
    let member: LiveMembership
    let diagnostics: SyncDiagnostics?
  }

  var sharingRoster: [SharingStatus.Member]? {
    guard !accountChanged else { return nil }
    return roster?.map {
      .init(displayName: $0.displayName, isSelf: $0.isSelf, isOwner: $0.role == .owner)
    }
  }

  func sharingStatus(live: PracticeLiveSync) -> SharingStatus {
    let phase = sharingPhase
    let member = displayEnrollment
    let showReport = phase == .checkFailed || live.isReady(for: self)
    let report = showReport ? member.flatMap { live.history(for: self, member: $0) } : nil
    let history = membershipFailure?.history
    let showCached = phase == .checkFailed || membershipFailure?.isOfflineRoster == true
    let cached = showCached && history?.member == member ? history?.diagnostics : nil
    let hasReport = report?.known == true
    let diagnostics = hasReport ? report?.diagnostics : cached ?? report?.diagnostics
    return SharingStatus(
      phase: phase, roster: sharingRoster, diagnostics: diagnostics,
      failure: phase == .checkFailed || membershipFailure?.isOfflineRoster == true
        ? membershipFailure?.code : nil,
      passFailure: report?.passFailure, knownEnrollment: member != nil,
      historyKnown: hasReport || cached != nil)
  }

  private var displayEnrollment: LiveMembership? {
    guard let user = currentUser, recordedUser == user, disconnectingUser != user, !sharingEnded
    else { return nil }
    if record == nil, let member = liveMembership, member.user == user { return member }
    let member: LiveMembership?
    if let record {
      guard record.completed || (!SyncPolicy.realDataEnabled && record.wasOwner == true) else {
        return nil
      }
      member = LiveMembership(user: user, log: record.logID, join: record.joinID)
    } else {
      member = membershipFailure?.history?.member
    }
    guard member?.user == user, member != endedMembership else { return nil }
    return member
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
      if membershipFailure.isOfflineRoster, liveMembership != nil { return .active }
      return .checkFailed
    }
    if sharingEnded { return .ended }
    if case .opening = page { return .opening }
    guard recordedUser == user else { return .opening }
    guard let record else { return busy && logReturn.phase == nil ? .opening : .notEnrolled }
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
        if let user, self.currentUser == user, !Task.isCancelled {
          let failure = SyncFailure.classify(error)
          // A cached enrollment can open offline before the first server reply.
          var status: MembershipFailure
          if failure == .offline, case .opening = self.page, self.liveMembership != nil {
            status = .offlineRoster
          } else {
            status = .check(failure)
          }
          let previous = self.membershipFailure
          let revision = self.revision
          status.history = await self.readMembershipHistory(user: user, previous: previous?.history)
          let unchanged = self.revision == revision && self.membershipFailure == previous
          if !Task.isCancelled, self.currentUser == user, unchanged {
            self.membershipFailure = status
          }
        }
        throw error
      }
    }
  }

  private func readMembershipHistory(
    user: UUID, previous: MembershipHistory?
  ) async -> MembershipHistory? {
    guard recordedUser == user, disconnectingUser != user, !sharingEnded,
      unreadableWidgetUser != user, let scope = try? self.scope(),
      let cached = try? scope.file.read(), record == nil || record == cached,
      cached.completed || (!SyncPolicy.realDataEnabled && cached.wasOwner == true),
      (try? needsEndCleanup(scope)) == false
    else { return nil }
    let member = binding(scope, cached)
    let lastKnown = previous?.member == member ? previous?.diagnostics : nil
    let report = try? await selectedJournal().sharingHistory(member.scope, enrollment: member.join)
    guard (try? check(scope)) != nil, recordedUser == user, disconnectingUser != user,
      !sharingEnded, member != endedMembership, (try? scope.file.read()) == cached,
      record == nil || record == cached, (try? needsEndCleanup(scope)) == false
    else { return nil }
    return MembershipHistory(member: member, diagnostics: report ?? lastKnown)
  }
}

extension PracticeLiveSync {
  struct SharingHistory {
    var diagnostics: SyncDiagnostics?
    var known = false
    var passFailure: SyncFailure?

    mutating func recordLocalFailure(_ report: SyncDiagnostics? = nil) {
      let latest = report ?? diagnostics
      known = known || report != nil
      diagnostics = SyncDiagnostics(
        lastSync: latest?.lastSync, pendingCount: latest?.pendingCount ?? 0,
        heldCount: latest?.heldCount ?? 0,
        integrityConflictCount: latest?.integrityConflictCount ?? 0,
        lastErrorCode: "local", clockSkewWarning: latest?.clockSkewWarning ?? false,
        status: .failed)
    }
  }
}
