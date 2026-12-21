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
      #expect(status.lastSuccess == "Never")
      #expect(status.details.isEmpty)
      #expect(status.retry == (phase == .checkFailed ? .membership : nil))
      if phase == .ended {
        #expect(status.value == "Practice · Sharing ended · Off")
        #expect(status.reportState == .off)
      } else if phase == .notEnrolled {
        #expect(status.value == "Practice · Not sharing · Not started")
        #expect(status.reportState == .off)
      } else {
        #expect(status.value == "Practice · Checking sharing…")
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
    #expect(joined.value == "Practice · Shared with Robin · Finish setup")
    #expect(joined.lastSuccess == "Never")
    #expect(joined.details.isEmpty)
    #expect(joined.retry == nil)
    #expect(joined.reportState == .waiting)
    let unknown = SharingStatus(phase: .redeemedUnresolved, roster: nil, diagnostics: offline)
    #expect(unknown.value == "Practice · Shared log · Finish setup")
  }

  @Test func onlyKnownSoloOwnerSeesJustYou() {
    let solo = SharingStatus(phase: .active, roster: [owner], diagnostics: synced)
    #expect(solo.value == "Practice · Just you · Synced")
    #expect(solo.reportState == .synced)
    let first = SharingStatus(phase: .active, roster: [owner], diagnostics: nil)
    #expect(first.value == "Practice · Just you · Waiting to sync")
    for roster in [nil, [], [partner]] {
      let status = SharingStatus(phase: .active, roster: roster, diagnostics: synced)
      #expect(status.value == "Practice · Shared log · Checking caregivers…")
      #expect(status.retry == .roster)
      #expect(status.reportState == .waiting)
    }
  }

  @Test func firstSuccessRequiredEvenWithNoPendingWrites() {
    for count in [0, 1] {
      let status = SharingStatus(
        phase: .active, roster: shared,
        diagnostics: SyncDiagnostics(pendingCount: count, status: .synced))
      #expect(status.value == "Practice · Shared with Sage · Waiting to sync")
      #expect(status.lastSuccess == "Never")
      #expect(status.details == (count == 0 ? [] : ["1 entry waiting"]))
      #expect(status.reportState == .waiting)
      #expect(status.retry == nil)
    }
  }

  @Test func pendingWritesOverridePriorSuccess() {
    for count in [1, 2] {
      let status = SharingStatus(
        phase: .active, roster: shared,
        diagnostics: SyncDiagnostics(lastSync: now, pendingCount: count, status: .synced))
      let waiting = count == 1 ? "1 entry waiting" : "2 entries waiting"
      #expect(status.value == "Practice · Shared with Sage · \(waiting)")
      #expect(status.details.isEmpty)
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
    #expect(today.value == "Practice · Shared with Sage · Synced")
    #expect(today.lastSuccess == now.formatted(date: .omitted, time: .shortened))
    let later = SharingStatus(
      phase: .active, roster: shared, diagnostics: synced, now: now.addingTimeInterval(172_800))
    #expect(later.lastSuccess == now.formatted(date: .abbreviated, time: .shortened))
  }

  @Test func offlineWithAndWithoutInMemoryRoster() {
    let cached = SharingStatus(phase: .active, roster: shared, diagnostics: offline, now: now)
    #expect(cached.value == "Practice · Last shared with Sage · Offline")
    #expect(cached.lastSuccess == now.formatted(date: .omitted, time: .shortened))
    #expect(cached.details == ["2 entries waiting"])
    #expect(cached.retry == .pass)
    #expect(cached.reportState == .waiting)
    let unknown = SharingStatus(phase: .active, roster: nil, diagnostics: offline)
    #expect(unknown.value == "Practice · Shared log · Offline")
    #expect(unknown.retry == .roster)
    #expect(unknown.details == ["2 entries waiting"])
    let relaunched = SharingStatus(
      phase: .active, roster: nil, diagnostics: nil, failure: .offline)
    #expect(relaunched.value == unknown.value)
    #expect(relaunched.lastSuccess == "Never")
    #expect(relaunched.reportState == .waiting)
  }

  @Test func outageOverridesFirstPassAndQueueButNotUnknownRoster() {
    let outage = SyncDiagnostics(
      pendingCount: 1, lastErrorCode: "unavailable", serverMaybePaused: true, status: .failed)
    let known = SharingStatus(phase: .active, roster: shared, diagnostics: outage)
    #expect(known.value == "Practice · Shared with Sage · Couldn’t sync")
    #expect(known.details == ["1 entry waiting"])
    #expect(known.retry == .pass)
    #expect(known.reportState == .failed)
    let unknown = SharingStatus(phase: .active, roster: nil, diagnostics: outage)
    #expect(unknown.health == "Checking caregivers…")
    #expect(unknown.retry == .roster)
    #expect(unknown.reportState == .waiting)
  }

  @Test func unresolvedWorkRemainsVisibleAfterSuccessfulPass() {
    let status = SharingStatus(
      phase: .active, roster: shared,
      diagnostics: SyncDiagnostics(
        lastSync: now, heldCount: 2, integrityConflictCount: 1, clockSkewWarning: true,
        status: .synced))
    #expect(status.health != "Synced")
    #expect(status.reportState != .synced)
    #expect(status.details.contains("1 conflict · This iPhone kept its copy."))
    #expect(status.details.contains("2 entries on hold"))
    #expect(status.details.contains { $0.contains("clock") })
    let held = SharingStatus(
      phase: .active, roster: shared,
      diagnostics: SyncDiagnostics(lastSync: now, heldCount: 1, status: .synced))
    #expect(held.reportState == .waiting)
    #expect(held.details == ["1 entry on hold"])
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
