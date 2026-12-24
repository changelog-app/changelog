import Core
import Foundation
import Supabase
import Synchronization
import XCTest

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class SupabaseSyncTransportTests: XCTestCase {
  private let scope = SyncFixture.scope

  #if DEBUG
    func testRealScopeRequiresFlagAndMatchingEnrollment() async throws {
      let real = SyncScope(accountID: scope.accountID, logID: scope.logID, practice: false)
      let client = try transport("enabled", scope: real)
      do {
        _ = try await client.upload([SyncFixture.line], scope: real)
        XCTFail("Disabled real transport sent a request")
      } catch let failure as SyncFailure {
        XCTAssertEqual(failure, .unauthorized)
      }
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let status = try await client.membership(logID: real.logID)
        XCTAssertEqual(status, .active)
        let receipt = try await client.upload([SyncFixture.line], scope: real)
        XCTAssertEqual(receipt.storedLines, [SyncFixture.line])
        let page = try await client.page(scope: real, since: nil, after: nil, limit: 500)
        XCTAssertEqual(page.rows.map(\.line), receipt.storedLines)
      }
    }
  #endif

  func testSuccessfulInsertAndDuplicateResponseBothCompareStoredContent() async throws {
    let root = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let directory = root.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let initial = try await journal.merge([SyncFixture.line])
    XCTAssertEqual(initial.appended, 1)

    for mode in ["success", "duplicate"] {
      let equal = " " + SyncFixture.line
      let receipt = try await transport(mode).upload([equal], scope: scope)
      XCTAssertEqual(receipt.scope, scope)
      XCTAssertNotNil(receipt.serverTime)
      XCTAssertEqual(receipt.storedLines, [SyncFixture.line])
      let result = try await journal.merge(receipt.storedLines)
      XCTAssertEqual(result.duplicates, 1)

      let changed = SyncFixture.line.replacingOccurrences(of: #""at":100"#, with: #""at":99"#)
      let conflicting = try await transport(mode).upload([changed], scope: scope)
      XCTAssertEqual(conflicting.storedLines, [SyncFixture.line])
      let local = Journal(url: directory.appending(path: "\(mode)/events.jsonl"))
      _ = try await local.merge([changed])
      let conflict = try await local.merge(conflicting.storedLines)
      XCTAssertEqual(conflict.conflicts, 1)
    }
  }

  func testPageRewindsThenUsesFullPrecisionKeyset() async throws {
    let transport = try transport("pages")
    let since = try Date.ISO8601FormatStyle().parse("2026-12-18T09:13:19.419507Z")
    let first = try await transport.page(scope: scope, since: since, after: nil, limit: 500)
    let cursor = try XCTUnwrap(first.rows.first?.cursor)
    XCTAssertEqual(first.scope, scope)
    let next = try await transport.page(scope: scope, since: since, after: cursor, limit: 500)
    XCTAssertEqual(next.rows.map(\.cursor.id), [SyncFixture.secondID])
    XCTAssertGreaterThan(try XCTUnwrap(next.rows.first?.cursor), cursor)
  }

  func testDuplicateBatchComparesStoredRowsAndRetriesOnlyMissingIDs() async throws {
    let rows = SyncFixture.batchIDs.map { SyncFixture.withID($0, in: SyncFixture.line) }
    var pending = rows
    pending[0] = " " + rows[0]
    pending[1] = rows[1].replacingOccurrences(of: #""at":100"#, with: #""at":99"#)
    SyncFixture.batchRequests.withLock { $0.removeAll() }
    let receipt = try await transport("batch").upload(pending, scope: scope)
    XCTAssertEqual(
      SyncFixture.batchRequests.withLock { $0 },
      ["members", "POST", "GET", "members", "POST", "GET"])
    XCTAssertEqual(Set(receipt.storedLines), Set(rows))
    let root = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let directory = root.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    _ = try await journal.merge(pending)
    let result = try await journal.merge(receipt.storedLines)
    XCTAssertEqual(result.duplicates, 3)
    XCTAssertEqual(result.conflicts, 1)
  }

  func testDuplicateWithNoVisibleRowsFailsWithoutRetry() async throws {
    do {
      _ = try await transport("missing").upload([SyncFixture.line], scope: scope)
      XCTFail("Unconfirmed batch acknowledged")
    } catch let error as SyncFailure {
      XCTAssertEqual(error, .invalidResponse)
    }
  }

  func testRealtimeInsertDecodesOnlyWithinSubscribedLog() throws {
    let record = try JSONDecoder().decode(SyncEventRecord.self, from: Data(SyncFixture.live.utf8))
    let row = try record.row(in: scope)
    XCTAssertEqual(row.cursor.id, SyncFixture.secondID)
    XCTAssertThrowsError(try record.row(in: SyncScope(accountID: scope.accountID, logID: UUID())))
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

  func testOutageAndPracticeGateSendNoEventBytes() async throws {
    for (mode, expected) in [
      ("outage", SyncFailure.unavailable), ("real", .unauthorized), ("rejoined", .unauthorized),
    ] {
      do {
        _ = try await transport(mode).upload([SyncFixture.line], scope: scope)
        XCTFail("Unverified practice log accepted")
      } catch let error as SyncFailure {
        XCTAssertEqual(error, expected)
      }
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
      do {
        _ = try await transport(mode).upload([SyncFixture.line], scope: scope)
        XCTFail("Authentication error was ignored")
      } catch let error as SyncFailure {
        XCTAssertEqual(error, .authentication)
      }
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

  func testUploadsAndSummariesNameOnlyARegisteredDevice() async throws {
    let summary = SyncSummary(
      lastFeedAtMs: 100, lastDiaperAtMs: nil, nursingSinceMs: nil, nursingBy: nil,
      stamp: .init(wall: 101, counter: 3))
    for device in [UUID(), nil] {
      SyncFixture.batchRequests.withLock { $0.removeAll() }
      SyncFixture.writers.withLock { $0.removeAll() }
      _ = try await transport("batch", device: device).upload(
        SyncFixture.batchIDs.map { SyncFixture.withID($0, in: SyncFixture.line) }, scope: scope)
      try await transport("summary", device: device).putSummary(summary, scope: scope)
      let writers = SyncFixture.writers.withLock { $0 }
      XCTAssertGreaterThan(writers.count, 1)
      XCTAssertTrue(writers.allSatisfy { $0 == device?.uuidString })
    }
  }

  private func transport(
    _ mode: String, scope: SyncScope = SyncFixture.scope, device: UUID? = nil
  ) throws -> SupabaseSyncTransport {
    #if DEBUG
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [SyncFixture.self]
      let session = URLSession(configuration: config)
      return try SupabaseSyncTransport(
        scope: scope, caregiverID: SyncFixture.caregiverID,
        url: XCTUnwrap(URL(string: "https://example.invalid/\(mode)")), network: session,
        device: { device })
    #else
      throw XCTSkip("Fixture transport is available in Debug builds.")
    #endif
  }
}

// Recorded synthetic rows and gateway outage; injected authentication faults. No auth headers retained.
private final class SyncFixture: URLProtocol {
  static let scope = SyncScope(
    accountID: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
    logID: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!)
  static let secondID = UUID(uuidString: "20000000-0000-4000-8000-000000000002")!
  static let caregiverID = UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
  static let batchIDs = (1...4).map { "20000000-0000-4000-8000-00000000000\($0)" }
  static let batchRequests = Mutex([String]())
  static let writers = Mutex([String?]())

  static func withID(_ id: String, in text: String) -> String {
    text.replacingOccurrences(of: batchIDs[0], with: id)
  }
  // Keep the recorded JSON and embedded journal line byte-for-byte.
  // swiftlint:disable line_length
  static let line =
    #"{"v":2,"id":"20000000-0000-4000-8000-000000000001","type":"bottle","at":100,"by":"10000000-0000-4000-8000-000000000001","hlc":[101,3]}"#
  static let first =
    #"{"id":"20000000-0000-4000-8000-000000000001","line":"{\"v\":2,\"id\":\"20000000-0000-4000-8000-000000000001\",\"type\":\"bottle\",\"at\":100,\"by\":\"10000000-0000-4000-8000-000000000001\",\"hlc\":[101,3]}","log_id":"00000000-0000-4000-8000-000000000010","created_at":"2026-12-18T09:13:24.419507+00:00"}"#
  static let live =
    #"{"id":"20000000-0000-4000-8000-000000000002","line":"{\"v\":2,\"id\":\"20000000-0000-4000-8000-000000000002\",\"type\":\"bottle\",\"at\":102,\"by\":\"10000000-0000-4000-8000-000000000001\",\"hlc\":[102,0]}","type":"bottle","at_ms":102,"hlc_c":0,"hlc_w":102,"log_id":"00000000-0000-4000-8000-000000000010","created_at":"2026-12-18T09:13:41.965873+00:00","created_by":"00000000-0000-4000-8000-000000000001","by_caregiver":"10000000-0000-4000-8000-000000000001"}"#
  static let duplicate =
    #"{"code":"23505","details":null,"hint":null,"message":"duplicate key value violates unique constraint \"events_pkey\""}"#
  // swiftlint:enable line_length

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    do {
      let url = try XCTUnwrap(request.url)
      if request.httpMethod == "POST" {
        Self.writers.withLock { $0.append(request.value(forHTTPHeaderField: "x-device-id")) }
      }
      if url.pathComponents[1] == "offline" {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        return
      }
      let (status, body) = try replay(url)
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url, statusCode: status, httpVersion: nil,
          headerFields: ["Date": "Fri, 18 Dec 2026 09:13:24 GMT"]))
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      XCTFail("Unexpected request")
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  private func replay(_ url: URL) throws -> (Int, String) {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let mode = url.pathComponents[1]
    if url.lastPathComponent == "membership_status" {
      let params = try XCTUnwrap(try body() as? [String: Any])
      XCTAssertEqual(params["log_id"] as? String, Self.scope.logID.uuidString)
      XCTAssertEqual(params["practice"] as? Bool, mode != "enabled")
      if mode == "enabled" { return (200, #""active""#) }
      if mode == "expired" { return (401, "") }
      if mode == "paused" { return (503, "") }
      return (200, #""removed""#)
    }
    if mode == "batch" {
      let step = url.lastPathComponent == "members" ? "members" : request.httpMethod ?? ""
      let count = Self.batchRequests.withLock {
        $0.append(step)
        return $0.count
      }
      guard count <= 6 else { throw URLError(.badServerResponse) }
    }
    func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
    if url.lastPathComponent == "members" {
      XCTAssertEqual(value("select"), "caregiver_id,logs!inner(practice)")
      XCTAssertEqual(value("user_id"), "eq.\(Self.scope.accountID.uuidString)")
      XCTAssertEqual(value("log_id"), "eq.\(Self.scope.logID.uuidString)")
      XCTAssertEqual(value("caregiver_id"), "eq.\(Self.caregiverID.uuidString)")
      XCTAssertEqual(value("status"), "eq.active")
      XCTAssertEqual(value("logs.practice"), mode == "enabled" ? "eq.false" : "eq.true")
      if mode == "enabled" {
        return (200, #"[{"caregiver_id":"\#(Self.caregiverID)","logs":{"practice":false}}]"#)
      }
      if mode == "outage" { return (500, #"{"message":"An unexpected error occurred"}"#) }
      if mode == "unauthenticated" { return (401, "") }
      if mode == "forbidden" { return (403, "") }
      if mode == "permission" { return (400, #"{"code":"42501","message":"Permission denied"}"#) }
      if mode == "real" || mode == "rejoined" { return (200, "[]") }
      return (
        200, #"[{"caregiver_id":"10000000-0000-4000-8000-000000000001","logs":{"practice":true}}]"#
      )
    }
    guard !["real", "rejoined", "outage"].contains(mode) else { throw URLError(.badServerResponse) }
    if mode == "summary" {
      XCTAssertEqual(url.lastPathComponent, "put_summary")
      try verifySummary()
      return (204, "")
    }
    XCTAssertEqual(url.lastPathComponent, "events")
    return try events(mode: mode, value: value)
  }

  private func verifySummary() throws {
    let params = try body() as? [String: Any]
    XCTAssertEqual(params?["hlc_w"] as? Int, 101)
    XCTAssertEqual(params?["hlc_c"] as? Int, 3)
    XCTAssertEqual(params?["log_id"] as? String, Self.scope.logID.uuidString)
    let fields = try XCTUnwrap(params?["fields"] as? [String: Any])
    XCTAssertEqual(fields["last_feed_at_ms"] as? Int, 100)
    for key in ["last_diaper_at_ms", "nursing_since_ms", "nursing_by"] {
      XCTAssertTrue(fields[key] is NSNull)
    }
  }

  private func events(mode: String, value: (String) -> String?) throws -> (Int, String) {
    if request.httpMethod == "POST" {
      XCTAssertEqual(value("on_conflict"), "log_id,id")
      XCTAssertTrue(
        request.value(forHTTPHeaderField: "Prefer")?.contains("resolution=ignore-duplicates")
          == true)
      let rows = try XCTUnwrap(try body() as? [[String: String]])
      let row = try XCTUnwrap(rows.first)
      XCTAssertEqual(Set(row.keys), ["log_id", "line"])
      XCTAssertEqual(row["log_id"], Self.scope.logID.uuidString)
      if mode == "batch" {
        let ids = try rows.map { try SyncEventRecord.lineID(XCTUnwrap($0["line"])).uuidString }
        if ids == Self.batchIDs { return (409, Self.duplicate) }
        XCTAssertEqual(ids, Array(Self.batchIDs.suffix(2)))
      }
      return ["duplicate", "missing"].contains(mode) ? (409, Self.duplicate) : (201, "")
    }
    XCTAssertEqual(value("log_id"), "eq.\(Self.scope.logID.uuidString)")
    if mode == "batch" {
      let all = value("id") == "in.(\(Self.batchIDs.joined(separator: ",")))"
      let ids = all ? Self.batchIDs.prefix(2) : Self.batchIDs.suffix(2)
      if !all { XCTAssertEqual(value("id"), "in.(\(ids.joined(separator: ",")))") }
      return (200, "[" + ids.map { Self.withID($0, in: Self.first) }.joined(separator: ",") + "]")
    }
    if mode == "missing" { return (200, "[]") }
    if mode == "enabled", value("limit") == "500" { return (200, "[\(Self.first)]") }
    if mode == "pages" {
      XCTAssertEqual(value("limit"), "500")
      XCTAssertEqual(value("order"), "created_at.asc.nullslast,id.asc.nullslast")
      XCTAssertEqual(value("created_at"), "gte.2026-12-18T09:13:19.419507Z")
      if let filter = value("or") {
        let time = "2026-12-18T09:13:24.419507Z"
        XCTAssertEqual(
          filter,
          "(created_at.gt.\(time),and(created_at.eq.\(time),id.gt.20000000-0000-4000-8000-000000000001))"
        )
        return (200, "[\(Self.live)]")
      }
    } else {
      XCTAssertEqual(value("id"), "in.(20000000-0000-4000-8000-000000000001)")
    }
    return (200, "[\(Self.first)]")
  }

  private func body() throws -> Any {
    if let data = request.httpBody { return try JSONSerialization.jsonObject(with: data) }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }
    return try JSONSerialization.jsonObject(with: stream)
  }
}
