import Foundation
import Testing

#if DEBUG
  extension CaregiverFlowTests {
    @Test(arguments: [false, true])
    func inviteReconcilesAtExpiryAndOnReturn(joinWhileAway: Bool) async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let owner = exitFlow(UUID(), directory: directory, hub: hub) {}
      owner.startCreate()
      await owner.submit(name: "Owner")
      await owner.makeInvite()
      let invite = try #require(owner.invite)
      // Simulate local expiry before the server reports a last-second redemption.
      let expired = MembershipInvite(code: invite.code, expiresAt: .distantPast)
      owner.invite = expired
      if joinWhileAway {
        await owner.watchInvite(expired, resuming: false)
        #expect(owner.invite != nil)
      }
      let guest = hub.endpoint(userID: UUID())
      _ = try await guest.acceptInvite(
        code: invite.code, displayName: "Guest", caregiverID: UUID())
      await owner.watchInvite(expired, resuming: joinWhileAway)
      #expect(owner.invite == nil)
      #expect(owner.roster?.last?.displayName == "Guest")
    }

    @Test func spokenInviteExpiry() {
      #expect(MembershipInvite.label(seconds: 599).hasSuffix("10 minutes"))
      #expect(MembershipInvite.label(seconds: 60).hasSuffix("1 minute"))
      #expect(MembershipInvite.label(seconds: 59).hasSuffix("less than a minute"))
    }
  }
#endif
