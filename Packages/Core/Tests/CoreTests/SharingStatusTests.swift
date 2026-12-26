import Core
import Foundation
import Testing

struct SharingStatusTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private let owner = SharingStatus.Member(displayName: "Robin", isSelf: true, isOwner: true)
  private let partner = SharingStatus.Member(displayName: "Sage", isSelf: false, isOwner: false)
  private var shared: [SharingStatus.Member] { [owner, partner] }
  private var synced: SyncDiagnostics { SyncDiagnostics(lastSync: now, status: .synced) }
  private var offline: SyncDiagnostics {
    SyncDiagnostics(
      lastSync: now, pendingCount: 2, lastErrorCode: SyncFailure.offline.rawValue, status: .failed)
  }

  @Test func inactivePhasesDiscardOldNamesAndDiagnostics() {
    for phase in [SharingStatus.Phase.opening, .checkFailed, .notEnrolled, .ended] {
      let status = SharingStatus(
        phase: phase, roster: shared, diagnostics: offline, failure: .offline)
      #expect(status.lastSuccess == nil)
      #expect(status.details.isEmpty)
      #expect(!status.showsOfflineIcon)
      #expect(status.retry == (phase == .checkFailed ? .membership : nil))
      if phase == .ended {
        #expect(status.value == "Sharing ended")
        #expect(status.reportState == .off)
      } else if phase == .notEnrolled {
        #expect(status.value == "This iPhone only")
        #expect(status.reportState == .off)
      } else {
        let expected = phase == .checkFailed ? "Couldn’t check sharing" : "Checking sharing…"
        #expect(status.value == expected)
        #expect(status.reportState == .waiting)
      }
    }
  }

  @Test func historyChoiceComesBeforeRosterAndHealth() {
    let joined = SharingStatus(
      phase: .redeemedUnresolved,
      roster: [
        .init(displayName: "Sage", isSelf: true, isOwner: false),
        .init(displayName: "Robin", isSelf: false, isOwner: true),
      ], diagnostics: offline)
    #expect(joined.value == "Shared with Robin · Finish setup")
    #expect(joined.lastSuccess == nil)
    #expect(joined.details.isEmpty)
    #expect(joined.retry == nil)
    #expect(joined.reportState == .waiting)
    let unknown = SharingStatus(phase: .redeemedUnresolved, roster: nil, diagnostics: offline)
    #expect(unknown.value == "Shared log · Finish setup")
  }

  @Test func onlyKnownSoloOwnerSeesJustYou() {
    let solo = SharingStatus(phase: .active, roster: [owner], diagnostics: synced)
    #expect(solo.value == "Just you")
    #expect(!solo.showsProblem && solo.retry == nil)
    #expect(solo.reportState == .synced)
    let first = SharingStatus(phase: .active, roster: [owner], diagnostics: nil)
    #expect(first.value == "Just you · Waiting to sync")
    for roster in [nil, [], [partner]] {
      let status = SharingStatus(phase: .active, roster: roster, diagnostics: synced)
      #expect(status.value == "Shared log · Checking caregivers…")
      #expect(status.retry == .roster)
      #expect(status.reportState == .waiting)
    }
  }

  @Test func firstSuccessRequiredEvenWithNoPendingWrites() {
    for count in [0, 1] {
      let status = SharingStatus(
        phase: .active, roster: shared,
        diagnostics: SyncDiagnostics(pendingCount: count, status: .synced))
      #expect(status.value == "Shared with Sage · Waiting to sync")
      #expect(status.lastSuccess == "Never")
      #expect(status.details == [count == 0 ? "0 entries waiting" : "1 entry waiting"])
      #expect(status.reportState == .waiting)
      #expect(status.retry == .pass)
    }
  }

  @Test func pendingWritesOverridePriorSuccess() {
    for count in [1, 2] {
      let status = SharingStatus(
        phase: .active, roster: shared,
        diagnostics: SyncDiagnostics(lastSync: now, pendingCount: count, status: .synced))
      let waiting = count == 1 ? "1 entry waiting" : "2 entries waiting"
      #expect(status.value == "Shared with Sage · Waiting to sync")
      #expect(status.details == [waiting])
      #expect(status.reportState == .waiting)
    }
  }

  @Test func reconnectingDoesNotShowPreviousSuccessAsCurrent() {
    let status = SharingStatus(
      phase: .active, roster: shared, diagnostics: SyncDiagnostics(lastSync: now), now: now)
    #expect(status.health == "Waiting to sync")
    #expect(status.lastSuccess == now.formatted(date: .omitted, time: .shortened))
    #expect(status.reportState == .waiting)
  }

  @Test func successIncludesDateOnlyAcrossCalendarDays() {
    let today = SharingStatus(phase: .active, roster: shared, diagnostics: synced, now: now)
    #expect(today.value == "Shared with Sage")
    #expect(!today.showsProblem && today.retry == nil && !today.showsOfflineIcon)
    #expect(today.reportState == .synced)
    #expect(today.lastSuccess == now.formatted(date: .omitted, time: .shortened))
    let later = SharingStatus(
      phase: .active, roster: shared, diagnostics: synced, now: now.addingTimeInterval(172_800))
    #expect(later.lastSuccess == now.formatted(date: .abbreviated, time: .shortened))
  }

  @Test func offlineWithAndWithoutInMemoryRoster() {
    let cached = SharingStatus(phase: .active, roster: shared, diagnostics: offline, now: now)
    #expect(cached.value == "Last shared with Sage · Offline")
    #expect(cached.lastSuccess == now.formatted(date: .omitted, time: .shortened))
    #expect(cached.details == ["2 entries waiting"])
    #expect(cached.retry == .pass)
    #expect(cached.reportState == .waiting)
    let unknown = SharingStatus(phase: .active, roster: nil, diagnostics: offline)
    #expect(unknown.value == "Shared log · Offline")
    #expect(unknown.retry == .roster)
    #expect(unknown.details == ["2 entries waiting"])
    let relaunched = SharingStatus(
      phase: .active, roster: nil, diagnostics: nil, failure: .offline)
    #expect(relaunched.value == unknown.value)
    #expect(relaunched.lastSuccess == nil)
    #expect(relaunched.reportState == .waiting)
  }

  @Test func outageOverridesFirstPassAndQueueButNotUnknownRoster() {
    let outage = SyncDiagnostics(
      pendingCount: 1, lastErrorCode: "unavailable", serverMaybePaused: true, status: .failed)
    let known = SharingStatus(phase: .active, roster: shared, diagnostics: outage)
    #expect(known.value == "Shared with Sage · Couldn’t sync")
    #expect(known.details == ["1 entry waiting"])
    #expect(known.retry == .pass)
    #expect(known.reportState == .failed)
    let unknown = SharingStatus(phase: .active, roster: nil, diagnostics: outage)
    #expect(unknown.health == "Couldn’t sync")
    #expect(unknown.retry == .roster)
    #expect(unknown.reportState == .waiting)
  }

  @Test func unresolvedWorkRemainsVisibleAfterSuccessfulPass() {
    let status = SharingStatus(
      phase: .active, roster: shared,
      diagnostics: SyncDiagnostics(
        lastSync: now, heldCount: 2, integrityConflictCount: 1, clockSkewWarning: true,
        status: .synced))
    #expect(status.showsProblem && status.reportState == .failed && status.retry == nil)
    #expect(status.details.contains("1 conflict · This iPhone kept its copy."))
    #expect(status.details.contains("2 entries on hold"))
    #expect(status.details.contains { $0.contains("clock") })
    let held = SharingStatus(
      phase: .active, roster: shared,
      diagnostics: SyncDiagnostics(lastSync: now, heldCount: 1, status: .synced))
    #expect(held.reportState == .waiting && held.retry == .pass)
    #expect(held.details == ["0 entries waiting", "1 entry on hold"])
  }

  /// Everything else syncs, and no pass can settle it. Today and Timeline need a failure to speak.
  @Test func conflictStaysInSettingsWithoutARetry() {
    func status(_ error: SyncFailure?) -> SharingStatus {
      SharingStatus(
        phase: .active, roster: shared,
        diagnostics: SyncDiagnostics(
          lastSync: now, integrityConflictCount: 1, lastErrorCode: error?.rawValue,
          status: error == nil ? .synced : .failed))
    }
    let kept = status(nil)
    #expect(kept.reportState == .failed && kept.retry == nil && kept.showsProblem)
    #expect(kept.value == "Shared with Sage · Sync conflict")
    #expect(kept.details.contains("1 conflict · This iPhone kept its copy."))
    let failed = status(.invalidResponse)
    #expect(failed.reportState == .failed && failed.retry == .pass)
    #expect(failed.value == "Shared with Sage · Couldn’t sync")
  }

  @Test func failedCheckPreservesOnlyMatchingEnrollmentHistory() {
    for failure in [SyncFailure.offline, .unavailable, .authentication] {
      let failed = SharingStatus(
        phase: .checkFailed, roster: [owner], diagnostics: offline, failure: failure,
        knownEnrollment: true, now: now)
      #expect(failed.relationship == "Shared log")
      #expect(failed.health == (failure == .offline ? "Offline" : "Couldn’t sync"))
      #expect(failed.lastSuccess == now.formatted(date: .omitted, time: .shortened))
      #expect(failed.details == ["2 entries waiting"])
      #expect(failed.showsProblem && failed.retry == .membership)
      #expect(failed.showsOfflineIcon == (failure != .authentication))
      #expect(failed.reportState == .waiting)
    }
    let first = SharingStatus(
      phase: .checkFailed, roster: shared, diagnostics: .init(), failure: .offline,
      knownEnrollment: true)
    #expect(first.lastSuccess == "Never")
    let unknown = SharingStatus(
      phase: .checkFailed, roster: shared, diagnostics: .init(), failure: .offline,
      knownEnrollment: true, historyKnown: false)
    #expect(unknown.lastSuccess == nil && unknown.details.isEmpty)
  }

  @Test func onlyPassAndMembershipReachabilityFailuresShowTopIcon() {
    let socketOnly = SharingStatus(phase: .active, roster: shared, diagnostics: offline)
    #expect(!socketOnly.showsOfflineIcon)
    for failure in [SyncFailure.offline, .unavailable, .invalidResponse] {
      let failed = SharingStatus(
        phase: .active, roster: shared, diagnostics: synced, passFailure: failure)
      #expect(failed.showsOfflineIcon == (failure != .invalidResponse))
      #expect(failed.showsProblem && failed.retry == .pass)
      #expect(failed.reportState == .synced)
    }
  }

  @Test func clockWarningDoesNotChangeHealthyReportState() {
    let clock = SharingStatus(
      phase: .active, roster: shared,
      diagnostics: .init(lastSync: now, clockSkewWarning: true, status: .synced))
    #expect(clock.showsProblem && clock.retry == .pass)
    #expect(clock.details.contains { $0.contains("clock") })
    #expect(clock.reportState == .synced)
  }

  @Test func unsentIndicatorUsesTenSecondGraceForEachNewSave() {
    #expect(UnsentEntryIndicator.isVisible(savedAt: nil, now: now))
    #expect(!UnsentEntryIndicator.isVisible(savedAt: now, now: now.addingTimeInterval(9.9)))
    #expect(UnsentEntryIndicator.isVisible(savedAt: now, now: now.addingTimeInterval(10)))
    #expect(
      !UnsentEntryIndicator.isVisible(
        savedAt: now.addingTimeInterval(30), now: now.addingTimeInterval(31)))
  }

  @Test func onlyExplicitConnectivityErrorsMeanOffline() {
    for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed] {
      #expect(SyncFailure.classify(URLError(code)) == .offline)
    }
    for code in [URLError.Code.timedOut, .cannotFindHost, .cannotConnectToHost] {
      #expect(SyncFailure.classify(URLError(code)) == .unavailable)
    }
    #expect(SyncFailure.classify(SyncFailure.authentication) == .authentication)
    let fallback = SyncFailure.classify(CancellationError(), fallback: .invalidResponse)
    #expect(fallback == .invalidResponse)
  }
}
