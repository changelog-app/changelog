import Foundation
import XCTest

#if DEBUG
  @MainActor
  final class MembershipClientTests: XCTestCase {
    func testPracticeMismatchPreservesCodeAndPendingMemberCannotReadOrApprove() async throws {
      let hub = InMemoryMembershipHub()
      let log = UUID()
      let ownerID = UUID()
      let guestID = UUID()
      hub.seed(logID: log, practice: false, ownerID: ownerID, lines: ["synthetic"])
      let owner = hub.endpoint(userID: ownerID, practice: false)
      let practiceGuest = hub.endpoint(userID: guestID)
      let guest = hub.endpoint(userID: guestID, practice: false)
      let invite = try await owner.createInvite(logID: log)
      await assertDenied(.invalidInvite) {
        _ = try await practiceGuest.acceptInvite(
          code: invite.code, displayName: "Guest", caregiverID: UUID())
      }
      let joined = try await guest.acceptInvite(
        code: invite.code, displayName: "  Guest\n", caregiverID: UUID())
      XCTAssertEqual(joined, log)
      let pending = try await owner.pendingMembers(logID: log)
      XCTAssertEqual(pending.map(\.id), [guestID])
      XCTAssertEqual(pending.map(\.displayName), ["Guest"])
      await assertDenied(.forbidden) { _ = try await guest.fetchLines(logID: log) }
      let joinID = try XCTUnwrap(pending.first?.joinID)
      await assertDenied(.forbidden) {
        try await guest.approve(logID: log, userID: guestID, joinID: joinID)
      }
      await assertDenied(.invalidInvite) {
        _ = try await hub.endpoint(userID: UUID(), practice: false)
          .acceptInvite(code: invite.code, displayName: "Other", caregiverID: UUID())
      }
      try await owner.approve(logID: log, userID: guestID, joinID: joinID)
      let lines = try await guest.fetchLines(logID: log)
      XCTAssertEqual(lines, ["synthetic"])
      await assertDenied(.forbidden) { _ = try await practiceGuest.fetchLines(logID: log) }
    }

    func testExpiryAndDeclineDoNotCreateActiveMembership() async throws {
      var now = Date(timeIntervalSince1970: 100)
      let hub = InMemoryMembershipHub(now: { now })
      let owner = hub.endpoint(userID: UUID())
      let guestID = UUID()
      let guest = hub.endpoint(userID: guestID)
      let log = try await owner.createLog(displayName: "Owner", caregiverID: UUID())
      let old = try await owner.createInvite(logID: log)
      now = old.expiresAt
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(code: old.code, displayName: "Guest", caregiverID: UUID())
      }
      let fresh = try await owner.createInvite(logID: log)
      _ = try await guest.acceptInvite(code: fresh.code, displayName: "Guest", caregiverID: UUID())
      let pending = try await owner.pendingMembers(logID: log)
      try await owner.decline(logID: log, userID: guestID, joinID: XCTUnwrap(pending.first?.joinID))
      let status = try await guest.myStatus(logID: log)
      XCTAssertEqual(status, .removed)
      await assertDenied(.forbidden) { _ = try await guest.fetchLines(logID: log) }
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(
          code: fresh.code, displayName: "Guest", caregiverID: UUID())
      }
    }

    func testUnsignedEndpointAndMismatchedPinRejected() async {
      let client = InMemoryMembershipHub().endpoint(userID: nil)
      XCTAssertThrowsError(try client.pinned(to: UUID()))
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
      await assertDenied(.forbidden) {
        try await owner.approve(logID: log, userID: guestID, joinID: first)
      }
      await assertDenied(.forbidden) {
        try await owner.decline(logID: log, userID: guestID, joinID: first)
      }
      try await owner.approve(logID: log, userID: guestID, joinID: second)
      await assertDenied(.forbidden) { try await guest.leave(logID: log, joinID: first) }
      await assertDenied(.forbidden) {
        try await owner.remove(logID: log, userID: guestID, joinID: first)
      }
      await assertDenied(.forbidden) { try await guest.deleteLog(logID: log) }
      await assertDenied(.forbidden) {
        try await hub.endpoint(userID: ownerID, practice: false).deleteLog(logID: log)
      }
      await assertDenied(.forbidden) { try await owner.leave(logID: log, joinID: second) }
      let members = try await owner.activeMembers(logID: log)
      XCTAssertEqual(members.map(\.joinID), [second])
      try await owner.remove(logID: log, userID: guestID, joinID: second)
      await assertDenied(.forbidden) { _ = try await guest.fetchLines(logID: log) }
      _ = try await join()
      let outstanding = try await owner.createInvite(logID: log)
      try await owner.deleteLog(logID: log)
      let gone = try await guest.myStatus(logID: log)
      XCTAssertEqual(gone, .removed)
      await assertDenied(.invalidInvite) {
        _ = try await guest.acceptInvite(
          code: outstanding.code, displayName: "Guest", caregiverID: nonce)
      }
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
      try await owner.decline(logID: log, userID: guestID, joinID: XCTUnwrap(original?.joinID))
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
