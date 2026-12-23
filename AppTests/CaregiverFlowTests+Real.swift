#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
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
      let practice = launch()
      practice.startCreate()
      await practice.submit(name: "Sample")
      let original = try #require(practice.liveMembership)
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
        #expect(try await client.endedPracticeLogs().map(\.id) == [member.log])
        try await client.deleteEndedPracticeLog(logID: member.log)
        #expect(try await client.endedPracticeLogs().isEmpty)
      }
      #expect(practice.liveMembership == original)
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
