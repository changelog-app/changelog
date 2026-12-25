#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    @Test func realStatusReflectsRosterAndSyncHealth() {
      SyncPolicy.$realDataOverride.withValue(true) {
        let owner = SharingStatus.Member(displayName: "Owner", isSelf: true, isOwner: true)
        let guest = SharingStatus.Member(displayName: "Robin", isSelf: false, isOwner: false)
        let synced = SyncDiagnostics(lastSync: .now, status: .synced)
        func active(_ report: SyncDiagnostics?, roster: [SharingStatus.Member]?) -> SharingStatus {
          SharingStatus(phase: .active, roster: roster, diagnostics: report)
        }
        #expect(active(synced, roster: [owner]).value == "Just you · Synced")
        #expect(active(synced, roster: nil).retry == .roster)
        let roster = [owner, guest]
        #expect(active(nil, roster: roster).value == "Shared with Robin · Waiting to sync")
        let pending = SyncDiagnostics(lastSync: .now, pendingCount: 2)
        #expect(active(pending, roster: roster).value == "Shared with Robin · 2 entries waiting")
        let offline = SyncDiagnostics(lastErrorCode: SyncFailure.offline.rawValue, status: .failed)
        #expect(active(offline, roster: roster).value == "Last shared with Robin · Offline")
        #expect(active(offline, roster: nil).value == "Shared log · Offline")
        let failed = active(SyncDiagnostics(status: .failed), roster: roster)
        #expect(failed.value == "Shared with Robin · Couldn’t sync" && failed.retry == .pass)
        let ended = SharingStatus(phase: .ended, roster: roster, diagnostics: synced)
        #expect(ended.value == "Sharing ended · Off")
      }
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func realJoinRequiresContinueAfterInterruptedFetch(_ choice: JoinChoice) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await interruptedFetchResumesOnlyConfirmedChoice(choice)
      }
    }

    @Test(arguments: [ExitPath.leave, .remove, .end, .delete])
    func realExitKeepsJournalAndRequiresNewEnrollment(_ path: ExitPath) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await confirmedExitKeepsEntriesAndCanRestart(path)
      }
    }

    @Test func practiceOwnerCannotResumeAsRealOwner() async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let hub = InMemoryMembershipHub()
      let user = UUID()
      func launch() -> CaregiverFlow { exitFlow(user, directory: root, hub: hub) {} }
      let practice = await SyncPolicy.$realDataOverride.withValue(false) {
        let flow = launch()
        flow.startCreate()
        await flow.submit(name: "Sample")
        return flow
      }
      let original = try #require(practice.eligibleMembership)
      #expect(original.practice)
      try await SyncPolicy.$realDataOverride.withValue(true) {
        #expect(practice.liveMembership == nil)
        let flow = launch()
        try await flow.restoreForPush()
        await flow.refresh()
        #expect(flow.liveMembership == nil)
        #expect(flow.sharingPhase == .notEnrolled)
        flow.startCreate()
        await flow.submit(name: "Sample")
        let member = try #require(flow.liveMembership)
        #expect(!member.practice && member.log != original.log)
        let journal = try flow.selectedJournal()
        #expect(try await journal.load().isEmpty)
        let receipt = try await journal.joinReceipt(
          logID: member.log, joinID: member.join, scope: member.scope)
        #expect(receipt?.completed == true)
        let cold = launch()
        try await cold.restoreForPush()
        #expect(cold.liveMembership == member)
        await flow.confirm(.end, enrollment: member.join)
        let client = hub.endpoint(userID: user, practice: false)
        #expect(try await client.leftoverLogs().map(\.id) == [original.log, member.log])
        for log in try await client.leftoverLogs() {
          try await client.deleteLeftoverLog(logID: log.id)
        }
        #expect(try await client.leftoverLogs().isEmpty)
      }
      #expect(practice.eligibleMembership == original)
    }

    @Test func unreadableRealMembershipNeverFallsBackToPractice() async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let flow = exitFlow(UUID(), directory: root, hub: InMemoryMembershipHub()) {}
        let file = try flow.scope().file.url
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        await flow.refresh()
        #expect(flow.liveMembership == nil && flow.sharingPhase == .opening)
        #expect(flow.currentUser != nil)
        try FileManager.default.removeItem(at: file)
        await flow.refresh()
        #expect(flow.sharingPhase == .notEnrolled)
      }
    }
  }
#endif
