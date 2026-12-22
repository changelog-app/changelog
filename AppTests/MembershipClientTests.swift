import Foundation
import XCTest

#if DEBUG
  @MainActor
  final class MembershipClientTests: XCTestCase {
    func testPracticeMismatchPreservesCodeAndJoinGrantsImmediateRead() async throws {
      let hub = InMemoryMembershipHub()
      let log = UUID()
      let ownerID = UUID()
      let guestID = UUID()
      hub.seed(logID: log, practice: false, ownerID: ownerID, lines: ["synthetic"])
      let owner = hub.endpoint(userID: ownerID, practice: false)
      let practiceGuest = hub.endpoint(userID: guestID)
      let guest = hub.endpoint(userID: guestID, practice: false)
      let invite = try await owner.createInvite(logID: log)
      let wrongScope = try await hub.endpoint(userID: ownerID).inviteMemberName(code: invite.code)
      XCTAssertNil(wrongScope)
      let newAccount = try await guest.inviteMemberName(code: invite.code)
      XCTAssertNil(newAccount)
      await assertDenied(.invalidInvite) {
        _ = try await practiceGuest.acceptInvite(
          code: invite.code, displayName: "Guest", caregiverID: UUID())
      }
      let joined = try await guest.acceptInvite(
        code: invite.code, displayName: "  Guest\n", caregiverID: UUID())
      XCTAssertEqual(joined, log)
      let roster = try await owner.roster(logID: log)
      XCTAssertEqual(roster.map(\.id), [ownerID, guestID])
      XCTAssertEqual(roster.map(\.displayName), ["Owner", "Guest"])
      XCTAssertEqual(roster.map(\.isSelf), [true, false])
      XCTAssertNotNil(roster.first?.joinID)
      await assertDenied(.forbidden) { _ = try await practiceGuest.roster(logID: log) }
      await assertDenied(.invalidInvite) {
        _ = try await hub.endpoint(userID: UUID(), practice: false)
          .acceptInvite(code: invite.code, displayName: "Other", caregiverID: UUID())
      }
      let lines = try await guest.fetchLines(logID: log)
      XCTAssertEqual(lines, ["synthetic"])
      await assertDenied(.forbidden) { _ = try await practiceGuest.fetchLines(logID: log) }
    }

    func testPartnerSeesAllNamesButOnlyOwnEnrollment() async throws {
      let hub = InMemoryMembershipHub()
      let owner = hub.endpoint(userID: UUID())
      let log = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let guest = hub.endpoint(userID: UUID())
      let nonce = UUID()
      await assertDenied(.forbidden) { _ = try await guest.roster(logID: log) }
      for client in [guest, hub.endpoint(userID: UUID())] {
        let invite = try await owner.createInvite(logID: log)
        _ = try await client.acceptInvite(
          code: invite.code, displayName: "Guest", caregiverID: nonce)
      }
      let roster = try await guest.roster(logID: log)
      let membership = try await guest.recoverLog(caregiverID: nonce)
      XCTAssertEqual(roster.map(\.role), [.owner, .partner, .partner])
      XCTAssertEqual(roster.map(\.displayName), ["Owner", "Guest", "Guest"])
      XCTAssertEqual(roster.filter(\.isSelf).map(\.id), [try XCTUnwrap(guest.userID)])
      XCTAssertEqual(roster.compactMap(\.joinID), [try XCTUnwrap(membership?.joinID)])
      XCTAssertTrue(roster.compactMap(\.removalTarget).isEmpty)
    }

    func testExpiryRejectsJoinAndInvalidNamePreservesInvite() async throws {
      var now = Date(timeIntervalSince1970: 100)
      let hub = InMemoryMembershipHub(now: { now })
      let owner = hub.endpoint(userID: UUID())
      let guestID = UUID()
      let guest = hub.endpoint(userID: guestID)
      let log = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let old = try await owner.createInvite(logID: log)
      now = old.expiresAt
      let expired = try await owner.inviteMemberName(code: old.code)
      XCTAssertNil(expired)
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(code: old.code, displayName: "Guest", caregiverID: UUID())
      }
      let fresh = try await owner.createInvite(logID: log)
      await assertDenied(.invalidName) {
        _ = try await guest.acceptInvite(code: fresh.code, displayName: " \n", caregiverID: UUID())
      }
      let status = try await guest.membership(logID: log)
      XCTAssertEqual(status, .none)
      await assertDenied(.forbidden) { _ = try await guest.fetchLines(logID: log) }
      _ = try await guest.acceptInvite(code: fresh.code, displayName: "Guest", caregiverID: UUID())
    }

    func testUnsignedEndpointAndMismatchedPinRejected() async {
      let client = InMemoryMembershipHub().endpoint(userID: nil)
      XCTAssertThrowsError(try client.pinned(to: UUID()))
      await assertDenied(.unavailable) {
        _ = try await client.inviteMemberName(code: String(repeating: "a", count: 32))
      }
      await assertDenied(.unavailable) {
        _ = try await client.createLog(displayName: "Owner", caregiverID: UUID())
      }
    }

    func testExitRequiresRoleScopeAndCurrentEnrollment() async throws {
      let hub = InMemoryMembershipHub()
      let ownerID = UUID()
      let guestID = UUID()
      let owner = hub.endpoint(userID: ownerID)
      let guest = hub.endpoint(userID: guestID)
      let nonce = UUID()
      let log = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      func join() async throws -> UUID {
        let invite = try await owner.createInvite(logID: log)
        _ = try await guest.acceptInvite(
          code: invite.code, displayName: "Guest", caregiverID: nonce)
        let recovered = try await guest.recoverLog(caregiverID: nonce)
        return try XCTUnwrap(recovered?.joinID)
      }
      let first = try await join()
      try await guest.leave(logID: log, joinID: first)
      let second = try await join()
      await assertDenied(.forbidden) { try await guest.leave(logID: log, joinID: first) }
      await assertDenied(.forbidden) {
        try await owner.removeMember(logID: log, userID: guestID, joinID: first)
      }
      await assertDenied(.forbidden) { try await guest.deleteLog(logID: log) }
      await assertDenied(.forbidden) {
        try await hub.endpoint(userID: ownerID, practice: false).deleteLog(logID: log)
      }
      await assertDenied(.forbidden) { try await owner.leave(logID: log, joinID: second) }
      let members = try await owner.roster(logID: log)
      XCTAssertEqual(
        members.compactMap(\.removalTarget),
        [PendingCaregiver(id: guestID, displayName: "Guest", joinID: second)])
      try await owner.removeMember(logID: log, userID: guestID, joinID: second)
      await assertDenied(.forbidden) { _ = try await guest.roster(logID: log) }
      await assertDenied(.forbidden) { _ = try await guest.fetchLines(logID: log) }
      _ = try await join()
      let outstanding = try await owner.createInvite(logID: log)
      try await owner.deleteLog(logID: log)
      let gone = try await guest.membership(logID: log)
      XCTAssertEqual(gone, .none)
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(
          code: outstanding.code, displayName: "Guest", caregiverID: nonce)
      }
    }
  }

  extension MembershipClientTests {
    func testOnlyOwnerCanEndSharingAndDeleteTheRetainedLog() async throws {
      let hub = InMemoryMembershipHub()
      let ownerID = UUID()
      let owner = hub.endpoint(userID: ownerID)
      let guest = hub.endpoint(userID: UUID())
      let log = UUID()
      hub.seed(logID: log, ownerID: ownerID, lines: ["synthetic"])
      let invite = try await owner.createInvite(logID: log)
      _ = try await guest.acceptInvite(code: invite.code, displayName: "Guest", caregiverID: UUID())
      let pending = try await owner.createInvite(logID: log)
      await assertDenied(.forbidden) { try await guest.endSharing(logID: log) }
      await assertDenied(.forbidden) {
        try await hub.endpoint(userID: ownerID, practice: false).endSharing(logID: log)
      }
      try await owner.endSharing(logID: log)
      try await owner.endSharing(logID: log)
      for client in [owner, guest] {
        let status = try await client.membership(logID: log)
        XCTAssertEqual(status, .none)
        await assertDenied(.forbidden) { _ = try await client.fetchLines(logID: log) }
      }
      await assertDenied(.forbidden) { _ = try await owner.createInvite(logID: log) }
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(
          code: pending.code, displayName: "Guest", caregiverID: UUID())
      }
      await assertDenied(.forbidden) { try await guest.deleteLog(logID: log) }
      try await owner.deleteLog(logID: log)
      await assertDenied(.forbidden) { try await owner.endSharing(logID: log) }
    }

    func testEndedLogDeletionRequiresExactOwnedPracticeLog() async throws {
      var now = Date(timeIntervalSince1970: 100)
      let hub = InMemoryMembershipHub(now: { now })
      let id = UUID()
      let owner = hub.endpoint(userID: id)
      let real = hub.endpoint(userID: id, practice: false)
      let partner = hub.endpoint(userID: UUID())
      let first = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let invite = try await owner.createInvite(logID: first)
      _ = try await partner.acceptInvite(
        code: invite.code, displayName: "Partner", caregiverID: UUID())
      try await owner.endSharing(logID: first)
      now.addTimeInterval(60)
      let second = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      try await owner.endSharing(logID: second)
      let active = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let other = try await real.createLog(displayName: "Owner", caregiverID: UUID())
      try await real.endSharing(logID: other)

      let visible = try await owner.endedPracticeLogs()
      let hidden = try await partner.endedPracticeLogs()
      XCTAssertEqual(visible.map(\.id), [second, first])
      XCTAssertTrue(hidden.isEmpty)
      await assertDenied(.forbidden) { try await partner.deleteEndedPracticeLog(logID: first) }
      await assertDenied(.forbidden) { try await owner.deleteEndedPracticeLog(logID: active) }
      await assertDenied(.forbidden) { try await owner.deleteEndedPracticeLog(logID: other) }
      await assertDenied(.forbidden) { try await real.deleteEndedPracticeLog(logID: other) }
      try await owner.deleteEndedPracticeLog(logID: first)
      await assertDenied(.forbidden) { try await owner.deleteEndedPracticeLog(logID: first) }
      let remaining = try await owner.endedPracticeLogs()
      XCTAssertEqual(remaining.map(\.id), [second])
      let status = try await owner.membership(logID: active)
      XCTAssertEqual(status, .owner)
    }

    func testRecoveryBindsAccountScopeAndAcceptance() async throws {
      let hub = InMemoryMembershipHub()
      let owner = hub.endpoint(userID: UUID())
      let guestID = UUID()
      let caregiverID = UUID()
      let guest = hub.endpoint(userID: guestID)
      let log = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let first = try await owner.createInvite(logID: log)
      _ = try await guest.acceptInvite(
        code: first.code, displayName: "Guest", caregiverID: caregiverID)
      let original = try await guest.recoverLog(caregiverID: caregiverID)
      XCTAssertEqual(original?.logID, log)
      let other = try await owner.recoverLog(caregiverID: caregiverID)
      XCTAssertNil(other)
      let wrongScope = try await hub.endpoint(userID: guestID, practice: false)
        .recoverLog(caregiverID: caregiverID)
      XCTAssertNil(wrongScope)
      let newDevice = UUID()
      for nonce in [newDevice, caregiverID] {
        let invite = try await owner.createInvite(logID: log)
        let name = try await guest.inviteMemberName(code: invite.code)
        XCTAssertEqual(name, "Guest")
        _ = try await guest.acceptInvite(code: invite.code, displayName: "", caregiverID: nonce)
        let consumed = try await guest.inviteMemberName(code: invite.code)
        XCTAssertNil(consumed)
        let recovery = try await guest.recoverLog(caregiverID: nonce)
        XCTAssertEqual(recovery, original)
      }
      let members = try await owner.roster(logID: log)
      XCTAssertEqual(members.map(\.displayName), ["Owner", "Guest"])
      try await owner.removeMember(logID: log, userID: guestID, joinID: XCTUnwrap(original?.joinID))
      let revoked = try await guest.recoverLog(caregiverID: newDevice)
      XCTAssertNil(revoked)
      let second = try await owner.createInvite(logID: log)
      _ = try await guest.acceptInvite(
        code: second.code, displayName: "Guest", caregiverID: caregiverID)
      let rejoined = try await guest.recoverLog(caregiverID: caregiverID)
      XCTAssertEqual(rejoined?.logID, log)
      XCTAssertNotEqual(original?.joinID, rejoined?.joinID)
      await assertDenied(.unavailable) {
        _ = try await guest.createLog(displayName: "Guest", caregiverID: caregiverID)
      }
      let restored = try await guest.recoverLog(caregiverID: caregiverID)
      XCTAssertEqual(restored, rejoined)
    }

    func testOwnerSelfScanPreservesRoleAndRejectsNonceFromAnotherLog() async throws {
      let hub = InMemoryMembershipHub()
      let owner = hub.endpoint(userID: UUID())
      let first = UUID()
      let other = UUID()
      let log = try await owner.createLog(displayName: "Owner", caregiverID: first)
      _ = try await owner.createLog(displayName: "Other", caregiverID: other)
      let invite = try await owner.createInvite(logID: log)
      await assertDenied(.invalidInvite) {
        _ = try await owner.acceptInvite(code: invite.code, displayName: "", caregiverID: other)
      }
      let name = try await owner.inviteMemberName(code: invite.code)
      XCTAssertEqual(name, "Owner")
      let second = UUID()
      _ = try await owner.acceptInvite(
        code: invite.code, displayName: "Changed", caregiverID: second)
      let original = try await owner.recoverLog(caregiverID: first)
      let recovered = try await owner.recoverLog(caregiverID: second)
      XCTAssertEqual(recovered, original)
      let status = try await owner.membership(logID: log)
      XCTAssertEqual(status, .owner)
      await assertDenied(.invalidInvite) {
        _ = try await owner.acceptInvite(code: invite.code, displayName: "", caregiverID: UUID())
      }
    }

    private func assertDenied(
      _ expected: MembershipError, file: StaticString = #filePath, line: UInt = #line,
      operation: () async throws -> Void
    ) async {
      do {
        try await operation()
        XCTFail("Expected membership rejection", file: file, line: line)
      } catch {
        XCTAssertEqual(error as? MembershipError, expected, file: file, line: line)
      }
    }
  }
#endif
