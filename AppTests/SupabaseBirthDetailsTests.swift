import Foundation
import XCTest

@testable import Core

extension SupabaseSyncTransportTests {
  func testBirthDetailsKeepRemovalsAndSendOnlyWhatChanged() async throws {
    _ = SupabaseReplies.published.withLock { $0.removeAll() }
    let removal = BirthDetail<BirthDate>(
      id: SupabaseReplies.secondID, value: nil, stamp: .init(wall: 101, counter: 3))
    let row = BirthDetailsRow(details: BirthDetails(birthDate: removal), revision: 7)
    let read = try await transport("details").birthDetails(scope: scope)
    XCTAssertEqual(read, row)
    let none = try await transport("details-none").birthDetails(scope: scope)
    XCTAssertEqual(none, BirthDetailsRow())

    let waiting = WaitingBirthDetails(
      birthDate: WaitingDetail(
        change: removal, seen: [SupabaseReplies.caregiverID], agreedRevision: 6))
    let stored = try await transport("details").putBirthDetails(waiting, scope: scope)
    XCTAssertEqual(stored, row)
    let sent = SupabaseReplies.published.withLock { $0 }
    XCTAssertEqual(sent.count, 1)
    let request = try JSONSerialization.jsonObject(with: Data((sent.first ?? "").utf8))
    let body = try XCTUnwrap(request as? [String: Any])
    XCTAssertEqual(body.keys.sorted(), ["changes", "log_id"])
    let changes = try XCTUnwrap(body["changes"] as? [String: [String: Any]])
    XCTAssertEqual(changes.keys.sorted(), ["birth_date"])
    XCTAssertEqual(changes["birth_date"]?["wall"] as? Int, 101)
    XCTAssertNil(changes["birth_date"]?["value"] as? String)
    XCTAssertEqual(
      changes["birth_date"]?["seen"] as? [String], [SupabaseReplies.caregiverID.uuidString])
    XCTAssertEqual(changes["birth_date"]?["agreed"] as? Int, 6)
    do {
      _ = try await transport("details-refused").birthDetails(scope: scope)
      XCTFail("Someone outside the log read its details")
    } catch {}
  }
}
