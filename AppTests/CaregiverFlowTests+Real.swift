#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    @Test func realStatusReflectsRosterAndSyncHealth() {
      let owner = SharingStatus.Member(displayName: "Owner", isSelf: true, isOwner: true)
      let guest = SharingStatus.Member(displayName: "Robin", isSelf: false, isOwner: false)
      let synced = SyncDiagnostics(lastSync: .now, status: .synced)
      func active(_ report: SyncDiagnostics?, roster: [SharingStatus.Member]?) -> SharingStatus {
        SharingStatus(phase: .active, roster: roster, diagnostics: report)
      }
      #expect(active(synced, roster: [owner]).value == "Just you")
      #expect(active(synced, roster: nil).retry == .roster)
      let roster = [owner, guest]
      #expect(active(nil, roster: roster).value == "Shared with Robin · Waiting to sync")
      let pending = SyncDiagnostics(lastSync: .now, pendingCount: 2)
      #expect(active(pending, roster: roster).details == ["2 entries waiting"])
      let offline = SyncDiagnostics(lastErrorCode: SyncFailure.offline.rawValue, status: .failed)
      #expect(active(offline, roster: roster).value == "Last shared with Robin · Offline")
      #expect(active(offline, roster: nil).value == "Shared log · Offline")
      let failed = active(SyncDiagnostics(status: .failed), roster: roster)
      #expect(failed.value == "Shared with Robin · Couldn’t sync" && failed.retry == .pass)
      let ended = SharingStatus(phase: .ended, roster: roster, diagnostics: synced)
      #expect(ended.value == "Sharing ended")
    }

    @Test func leftoverPracticeLogNeverResumesAndCanBeDeleted() async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let hub = InMemoryMembershipHub()
      let user = UUID()
      let leftover = UUID()
      let oldJoin = UUID()
      hub.seed(logID: leftover, practice: true, ownerID: user, ownerJoinID: oldJoin)
      let flow = exitFlow(user, directory: root, hub: hub) {}
      let real = try flow.scope().file.url
      let old = real.deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "practice/\(real.lastPathComponent)")
      try FileManager.default.createDirectory(
        at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
      let record = CaregiverMembershipRecord(logID: leftover, joinID: oldJoin, completed: true)
      let saved = try JSONEncoder().encode(record)
      try saved.write(to: old)

      try await flow.restoreForPush()
      await flow.refresh()
      #expect(flow.liveMembership == nil && flow.sharingPhase == .notEnrolled)
      flow.startCreate()
      await flow.submit(name: "Sample")
      let member = try #require(flow.liveMembership)
      #expect(member.log != leftover)
      await flow.confirm(.end, enrollment: member.enrollment)
      let client = hub.endpoint(userID: user)
      #expect(try await client.leftoverLogs().map(\.id) == [leftover, member.log])
      for log in try await client.leftoverLogs() {
        try await client.deleteLeftoverLog(logID: log.id)
      }
      #expect(try await client.leftoverLogs().isEmpty)
      #expect(try Data(contentsOf: old) == saved)
    }

    @Test func unreadableMembershipStaysOpeningUntilItReads() async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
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
#endif
