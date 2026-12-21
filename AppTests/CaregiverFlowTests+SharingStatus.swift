#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    @Test func offlineRelaunchUsesEnrollmentButNotNamesUntilRecovery() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var failure: URLError.Code?
      let hub = InMemoryMembershipHub(checkRecovery: { _ in
        if let failure { throw URLError(failure) }
      })
      let user = UUID()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(user, directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      try await join(owner, guest)
      failure = .notConnectedToInternet
      await guest.refresh()
      let stale = guest.sharingStatus(live: live)
      #expect(stale.value == "Practice · Last shared with Owner · Offline")

      let relaunched = exitFlow(user, directory: directory, hub: hub) {}
      await relaunched.refresh()
      #expect(relaunched.liveMembership == guest.liveMembership)
      #expect(relaunched.sharingStatus(live: live).value == "Practice · Shared log · Offline")
      #expect(relaunched.roster == nil)

      failure = .timedOut
      await relaunched.retrySharing(live: live)
      let failed = relaunched.sharingStatus(live: live)
      #expect(failed.retry == .membership && failed.reportState == .waiting)
      failure = nil
      await relaunched.retrySharing(live: live)
      let recovered = relaunched.sharingStatus(live: live)
      #expect(recovered.value == "Practice · Shared with Owner · Waiting to sync")
      #expect(relaunched.message == nil)
    }

    @Test func failedRecoveryAfterCreateRetriesInsteadOfReportingOff() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var loseReply = true
      let hub = InMemoryMembershipHub(checkRecovery: { membership in
        if loseReply, membership != nil { throw URLError(.networkConnectionLost) }
      })
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      await owner.refresh()
      owner.startCreate()
      await owner.submit(name: "Robin")
      let status = owner.sharingStatus(live: live)
      #expect(status.retry == .membership && status.reportState == .waiting)
      #expect(owner.message != nil)
      loseReply = false
      await owner.retrySharing(live: live)
      #expect(owner.message == nil)
      #expect(owner.sharingStatus(live: live).health == "Finish setup")
    }

    @Test func signingOutDuringRosterLookupHidesPreviousMembership() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      var signOut: (() async throws -> Void)?
      let hub = InMemoryMembershipHub(checkRoster: { try await signOut?() })
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      let live = PracticeLiveSync { _, _ in nil }
      try await join(owner, guest)
      signOut = { [weak owner] in
        try await owner?.account.signOut()
        #expect(owner?.sharingRoster == nil)
        await owner?.refresh()
      }
      await owner.checkMembership()
      #expect(owner.roster == nil && owner.liveMembership == nil)
      #expect(owner.sharingStatus(live: live).value == "Practice · Not sharing · Not started")
    }
  }
#endif
