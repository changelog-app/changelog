import Core
import Foundation
import Testing

#if DEBUG
  extension CaregiverFlowTests {
    @Test func failedRecoveryAfterLeavingStillOffersRetry() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      try await join(owner, guest)
      await guest.confirm(.leave, enrollment: try #require(guest.enrollment))
      await owner.makeInvite()
      hub.checkRecovery = { throw URLError(.notConnectedToInternet) }
      await guest.scan(try #require(owner.invite).code)
      let live = PracticeLiveSync { _, _ in nil }
      #expect(guest.sharingStatus(live: live).retry == .membership)
      hub.checkRecovery = {}
      await guest.retrySharing(live: live)
      guard case .join(nil) = guest.page else {
        Issue.record("Expected the new caregiver name prompt")
        return
      }
    }

    @Test func uncertainJoinRetriesRecoveryBeforeRedemption() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      owner.startCreate()
      await owner.submit(name: "Robin")
      await owner.makeInvite()
      let code = try #require(owner.invite).code
      await guest.refresh()
      await guest.scan(code)
      #expect(guest.record == nil)
      #expect(owner.roster?.count == 1)

      var replies = 0
      hub.didAccept = {
        replies += 1
        throw URLError(.networkConnectionLost)
      }
      await guest.submit(name: "Sage")
      #expect(replies == 1)
      hub.checkRecovery = { throw URLError(.notConnectedToInternet) }
      await guest.checkMembership()
      guard case .join(nil) = guest.page else {
        Issue.record("Lost the pending join")
        return
      }
      #expect(guest.membershipFailure != nil && guest.scannedCode == code)
      hub.checkRecovery = {}
      await guest.checkMembership()
      guard case .choice = guest.page else {
        Issue.record("Expected the local history choice")
        return
      }
      #expect(guest.scannedCode == nil && guest.membershipFailure == nil)
      #expect(replies == 1)
      guest.startCreate()
      guard case .choice = guest.page else {
        Issue.record("Create replaced unfinished setup")
        return
      }
    }

    @Test func malformedAndExpiredCodesAllowAnotherScan() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      let guest = exitFlow(UUID(), directory: directory, hub: hub) {}
      owner.startCreate()
      await owner.submit(name: "Robin")
      await owner.makeInvite()
      let code = try #require(owner.invite).code
      await guest.refresh()
      await guest.scan("invalid")
      guard case .unusableInvite = guest.page else {
        Issue.record("Expected Scan again")
        return
      }
      await guest.scan(code)
      hub.seedInvite(code: code, expiresAt: .distantPast, logID: try #require(owner.record).logID)
      await guest.submit(name: "Sage")
      guard case .unusableInvite = guest.page else {
        Issue.record("Expected Scan again after expiry")
        return
      }
      #expect(guest.scannedCode == nil)
      await owner.makeInvite()
      await guest.scan(try #require(owner.invite).code)
      await guest.submit(name: "Sage")
      #expect(guest.record?.logID == owner.record?.logID)
    }
  }
#endif
