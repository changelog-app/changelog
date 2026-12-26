import Foundation
import Supabase
import XCTest

@testable import Core

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class SupabaseSyncTransportTests: XCTestCase {
  private let scope = SupabaseReplies.scope

  func testPracticeScopeSendsNothing() async throws {
    let practice = SyncScope(accountID: scope.accountID, logID: scope.logID, practice: true)
    let client = try transport("enabled", scope: practice)
    await assertUpload(client, scope: practice, fails: .unauthorized)
    let real = try transport("enabled")
    let receipt = try await real.upload([SupabaseReplies.line], scope: scope)
    XCTAssertEqual(receipt.storedLines, [SupabaseReplies.line])
    let page = try await real.read(scope: scope, after: nil)
    XCTAssertEqual(page.rows.map(\.line), receipt.storedLines)
  }

  func testSuccessfulInsertAndDuplicateResponseBothCompareStoredContent() async throws {
    let root = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let directory = root.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let initial = try await journal.merge([SupabaseReplies.line])
    XCTAssertEqual(initial.appended, 1)

    for mode in ["success", "duplicate"] {
      let equal = " " + SupabaseReplies.line
      let receipt = try await transport(mode).upload([equal], scope: scope)
      XCTAssertEqual(receipt.scope, scope)
      XCTAssertNotNil(receipt.serverTime)
      XCTAssertEqual(receipt.storedLines, [SupabaseReplies.line])
      let result = try await journal.merge(receipt.storedLines)
      XCTAssertEqual(result.duplicates, 1)

      let changed = SupabaseReplies.line.replacingOccurrences(of: #""at":100"#, with: #""at":99"#)
      let conflicting = try await transport(mode).upload([changed], scope: scope)
      XCTAssertEqual(conflicting.storedLines, [SupabaseReplies.line])
      let local = Journal(url: directory.appending(path: "\(mode)/events.jsonl"))
      _ = try await local.merge([changed])
      let conflict = try await local.merge(conflicting.storedLines)
      XCTAssertEqual(conflict.conflicts, 1)
    }
  }

  func testCatchUpReadsOnFromTheLastRow() async throws {
    let client = try transport("enabled")
    let first = try await client.read(scope: scope, after: nil)
    let cursor = try XCTUnwrap(first.rows.first?.cursor)
    XCTAssertEqual(first.scope, scope)
    let same = try await client.read(scope: scope, after: cursor)
    XCTAssertTrue(same.rows.isEmpty)
    let next = try await transport("pages").read(scope: scope, after: cursor)
    XCTAssertEqual(next.rows.map(\.cursor.id), [SupabaseReplies.secondID])
    XCTAssertGreaterThan(try XCTUnwrap(next.rows.first?.cursor), cursor)
  }

  func testRefusedBatchReturnsOnlyWhatWasAlreadyThere() async throws {
    let rows = SupabaseReplies.batchIDs.map { SupabaseReplies.withID($0, in: SupabaseReplies.line) }
    var pending = rows
    pending[0] = " " + rows[0]
    pending[1] = rows[1].replacingOccurrences(of: #""at":100"#, with: #""at":99"#)
    SupabaseReplies.batchRequests.withLock { $0.removeAll() }
    let receipt = try await transport("batch").upload(pending, scope: scope)
    XCTAssertEqual(SupabaseReplies.batchRequests.withLock { $0 }, ["members", "POST", "GET"])
    XCTAssertEqual(receipt.storedLines, Array(rows.prefix(2)))
  }

  func testLargeEntryGoesUpInOneRequest() async throws {
    let lines = (1...101).map {
      SupabaseReplies.withID(
        String(format: "20000000-0000-4000-8000-%012d", $0), in: SupabaseReplies.line)
    }
    let receipt = try await transport("large").upload(lines, scope: scope)
    XCTAssertEqual(receipt.storedLines, lines)
  }

  func testDuplicateWithNoVisibleRowsFailsWithoutRetry() async throws {
    await assertUpload(try transport("missing"), scope: scope, fails: .invalidResponse)
  }

  func testLineTheLogNeverTakesIsNotAnAccountProblem() async throws {
    await assertUpload(try transport("refused"), scope: scope, fails: .refused)
  }

  func testRowDecodesOnlyWithinItsLog() throws {
    let record = try JSONDecoder().decode(
      SyncEventRecord.self, from: Data(SupabaseReplies.live.utf8))
    let row = try record.row(in: scope.logID)
    XCTAssertEqual(row.cursor.id, SupabaseReplies.secondID)
    XCTAssertThrowsError(try record.row(in: UUID()))
  }

  func testDisconnectAfterJoinSignalsRetry() async throws {
    let statuses = AsyncStream<RealtimeChannelStatus> {
      for status in [RealtimeChannelStatus.unsubscribed, .subscribing, .subscribed, .unsubscribed] {
        $0.yield(status)
      }
      $0.finish()
    }
    let joined = expectation(description: "Catch up on subscribe")
    do {
      try await SupabaseSyncTransport.observe(statuses) { joined.fulfill() }
      XCTFail("Disconnect went unnoticed")
    } catch let error as SyncFailure {
      XCTAssertEqual(error, .unavailable)
    }
    await fulfillment(of: [joined], timeout: 1)
  }

  func testOutageAndMissingEnrollmentSendNoEventBytes() async throws {
    for (mode, expected) in [
      ("outage", SyncFailure.unavailable), ("absent", .unauthorized), ("rejoined", .unauthorized),
    ] {
      await assertUpload(try transport(mode), scope: scope, fails: expected)
    }
  }

  func testReplicationErrorAfterSystemOKSignalsRetry() async throws {
    func message(_ status: String) -> RealtimeMessageV2 {
      RealtimeMessageV2(
        joinRef: nil, ref: nil, topic: "realtime:fixture", event: "system",
        payload: ["extension": .string("postgres_changes"), "status": .string(status)])
    }
    let (healthy, connected) = AsyncStream<RealtimeMessageV2>.makeStream()
    connected.yield(message("ok"))
    connected.finish()
    try await SupabaseSyncTransport.observeSystem(healthy)
    let (stream, continuation) = AsyncStream<RealtimeMessageV2>.makeStream()
    continuation.yield(message("ok"))
    continuation.yield(message("error"))
    continuation.finish()
    do {
      try await SupabaseSyncTransport.observeSystem(stream)
      XCTFail("Replication failure went unnoticed")
    } catch let error as SyncFailure {
      XCTAssertEqual(error, .unavailable)
    }
  }

  func testAuthenticationFailuresDoNotEndSharing() async throws {
    for mode in ["unauthenticated", "forbidden", "permission"] {
      await assertUpload(try transport(mode), scope: scope, fails: .authentication)
    }
  }

  func testMembershipRequiresSuccessfulScopedStatusReply() async throws {
    let status = try await transport("removed").membership(logID: scope.logID)
    XCTAssertEqual(status, .none)
    let failures: [(String, SyncFailure)] = [
      ("expired", .authentication), ("paused", .unavailable), ("offline", .offline),
    ]
    for (mode, expected) in failures {
      do {
        _ = try await transport(mode).membership(logID: scope.logID)
        XCTFail("Failed membership check treated as success")
      } catch let error as SyncFailure {
        XCTAssertEqual(error, expected)
      }
    }
  }

  func testSummaryUsesMonotonicRPCAndClearsAbsentFields() async throws {
    let summary = SyncSummary(
      lastFeedAtMs: 100, lastDiaperAtMs: nil, nursingSinceMs: nil, nursingBy: nil,
      stamp: .init(wall: 101, counter: 3))
    try await transport("summary").putSummary(summary, scope: scope)
  }

  func testContentGoesUpWithTheEntriesOrAlone() async throws {
    let now = Date(timeIntervalSince1970: 1_767_614_400)
    let content = try XCTUnwrap(
      WidgetContent(
        events: [CareEvent(date: now - 60, kind: .bottle(amount: nil))], now: now,
        calendar: .current))
    func published() -> [String] {
      SupabaseReplies.published.withLock {
        defer { $0 = [] }
        return $0
      }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let shown = String(bytes: try encoder.encode(content), encoding: .utf8) ?? ""
    for seen in [SupabaseReplies.secondID, nil] {
      let summary = SyncSummary(
        lastFeedAtMs: 100, lastDiaperAtMs: nil, nursingSinceMs: nil, nursingBy: nil,
        stamp: .init(wall: 101, counter: 3), content: content, through: seen)
      let id = seen.map { "\"\($0.uuidString)\"" } ?? "null"
      let rest = #""hlc_c":3,"hlc_w":101,"#
      let fields =
        #""fields":{"content":\#(shown),"last_diaper_at_ms":null,"last_feed_at_ms":100,"#
        + #""nursing_by":null,"nursing_since_ms":null,"through":\#(id)},"#
      let line = SupabaseReplies.line.replacingOccurrences(of: "\"", with: "\\\"")
      let log = "\"log_id\":\"\(scope.logID.uuidString)\""

      _ = published()
      let receipt = try await transport("content").upload(
        [SupabaseReplies.line], scope: scope, summary: summary)
      XCTAssertEqual(receipt.storedLines, [SupabaseReplies.line])
      let lines = "\"lines\":[\"\(line)\"],"
      XCTAssertEqual(published(), ["{\(fields)\(rest)\(lines)\(log),\"seen\":\(id)}"])
      try await transport("content").putSummary(summary, scope: scope)
      XCTAssertEqual(published(), ["{\(fields)\(rest)\(log)}"])

      // Another line has this ID, or the log never takes it: as with entries alone.
      let there = try await transport("content-duplicate").upload(
        [SupabaseReplies.line], scope: scope, summary: summary)
      XCTAssertEqual(there.storedLines, [SupabaseReplies.line])
      do {
        _ = try await transport("content-refused").upload(
          [SupabaseReplies.line], scope: scope, summary: summary)
        XCTFail("Upload was accepted")
      } catch { XCTAssertEqual(error as? SyncFailure, .refused) }
    }
  }

  func testUploadsAndSummariesNameOnlyARegisteredDevice() async throws {
    let summary = SyncSummary(
      lastFeedAtMs: 100, lastDiaperAtMs: nil, nursingSinceMs: nil, nursingBy: nil,
      stamp: .init(wall: 101, counter: 3))
    for device in [UUID(), nil] {
      SupabaseReplies.batchRequests.withLock { $0.removeAll() }
      SupabaseReplies.writers.withLock { $0.removeAll() }
      _ = try await transport("batch", device: device).upload(
        SupabaseReplies.batchIDs.map { SupabaseReplies.withID($0, in: SupabaseReplies.line) },
        scope: scope)
      try await transport("summary", device: device).putSummary(summary, scope: scope)
      let writers = SupabaseReplies.writers.withLock { $0 }
      XCTAssertGreaterThan(writers.count, 1)
      XCTAssertTrue(writers.allSatisfy { $0 == device?.uuidString })
    }
  }

  private func assertUpload(
    _ client: SupabaseSyncTransport, scope: SyncScope, fails expected: SyncFailure,
    line: UInt = #line
  ) async {
    do {
      _ = try await client.upload([SupabaseReplies.line], scope: scope)
      XCTFail("Upload was accepted", line: line)
    } catch {
      XCTAssertEqual(error as? SyncFailure, expected, line: line)
    }
  }

  private func transport(
    _ mode: String, scope: SyncScope = SupabaseReplies.scope, device: UUID? = nil
  ) throws -> SupabaseSyncTransport {
    #if DEBUG
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [SupabaseReplies.self]
      let session = URLSession(configuration: config)
      return try SupabaseSyncTransport(
        scope: scope, caregiverID: SupabaseReplies.caregiverID,
        url: XCTUnwrap(URL(string: "https://example.invalid/\(mode)")), network: session,
        device: { device })
    #else
      throw XCTSkip("Fixture transport is available in Debug builds.")
    #endif
  }
}
