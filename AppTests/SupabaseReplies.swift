import Core
import Foundation
import Synchronization
import XCTest

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// Recorded synthetic rows and gateway outage; injected authentication faults. No auth headers retained.
final class SupabaseReplies: URLProtocol {
  static let scope = SyncScope(
    accountID: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
    logID: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!, practice: false)
  static let secondID = UUID(uuidString: "20000000-0000-4000-8000-000000000002")!
  static let caregiverID = UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
  static let batchIDs = (1...4).map { "20000000-0000-4000-8000-00000000000\($0)" }
  static let batchRequests = Mutex([String]())
  static let writers = Mutex([String?]())
  /// Request bodies, keys sorted.
  static let published = Mutex([String]())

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
      XCTAssertEqual(params["practice"] as? Bool, false)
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
      XCTAssertEqual(value("logs.practice"), "eq.false")
      if mode == "outage" { return (500, #"{"message":"An unexpected error occurred"}"#) }
      if mode == "unauthenticated" { return (401, "") }
      if mode == "forbidden" { return (403, "") }
      if mode == "permission" { return (400, #"{"code":"42501","message":"Permission denied"}"#) }
      if mode == "absent" || mode == "rejoined" { return (200, "[]") }
      return (
        200, #"[{"caregiver_id":"10000000-0000-4000-8000-000000000001","logs":{"practice":false}}]"#
      )
    }
    guard !["absent", "rejoined", "outage"].contains(mode) else {
      throw URLError(.badServerResponse)
    }
    if mode == "summary" { XCTAssertEqual(url.lastPathComponent, "put_summary") }
    if url.lastPathComponent == "put_summary" {
      if mode == "summary" { try verifySummary() } else { try record(body()) }
      return (204, "")
    }
    if url.lastPathComponent == "add_events" { return try content(mode: mode) }
    if ["birth_details", "put_birth_details"].contains(url.lastPathComponent) {
      return try birthDetails(mode: mode, log: value("log_id"))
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

  /// The row as the server returns it: the birth date was removed, sex was never set.
  private func birthDetails(mode: String, log: String?) throws -> (Int, String) {
    if mode == "details-refused" { return (403, "") }
    let row = """
      {"log_id":"\(Self.scope.logID.uuidString.lowercased())","revision":7,"birth_date":null,\
      "birth_date_id":"\(Self.secondID.uuidString.lowercased())","birth_date_wall":101,\
      "birth_date_counter":3,"sex":null,"sex_id":null,"sex_wall":null,"sex_counter":null,\
      "decided":["\(Self.secondID.uuidString.lowercased())"]}
      """
    if request.httpMethod == "POST" {
      try record(body())
      return (200, row)
    }
    XCTAssertEqual(log, "eq.\(Self.scope.logID.uuidString)")
    return (200, mode == "details-none" ? "[]" : "[\(row)]")
  }

  private func record(_ params: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)
    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
    Self.published.withLock { $0.append(text) }
  }

  /// Entries and what widgets show, in one transaction.
  private func content(mode: String) throws -> (Int, String) {
    let params = try XCTUnwrap(try body() as? [String: Any])
    XCTAssertEqual(params["log_id"] as? String, Self.scope.logID.uuidString)
    XCTAssertEqual(params["lines"] as? [String], [Self.line])
    try record(params)
    if mode == "content-refused" { return (400, #"{"code":"23514","message":"Not yours"}"#) }
    return mode == "content-duplicate" ? (409, Self.duplicate) : (200, "false")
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
        XCTAssertEqual(ids, Self.batchIDs)
        return (409, Self.duplicate)
      }
      if mode == "refused" { return (400, #"{"code":"23514","message":"Not yours"}"#) }
      if mode == "large" {
        XCTAssertEqual(rows.count, 101)
        return (201, "")
      }
      return ["duplicate", "missing"].contains(mode) ? (409, Self.duplicate) : (201, "")
    }
    XCTAssertEqual(value("log_id"), "eq.\(Self.scope.logID.uuidString)")
    if ["batch", "large"].contains(mode) {
      let asked = try XCTUnwrap(value("id")).dropFirst(4).dropLast().split(separator: ",")
      let ids = mode == "batch" ? asked.prefix(2) : asked.prefix(100)
      let rows = ids.map { Self.withID(String($0), in: Self.first) }
      return (200, "[" + rows.joined(separator: ",") + "]")
    }
    if mode == "missing" { return (200, "[]") }
    if mode == "enabled", value("limit") != nil { return (200, "[\(Self.first)]") }
    if mode == "pages" {
      guard value("limit") == "500" else { return (200, "[\(Self.live)]") }
      XCTAssertEqual(value("created_at"), "lte.2026-12-18T09:13:41.965873Z")
      let time = "2026-12-18T09:13:24.419507Z"
      XCTAssertEqual(
        value("or"),
        "(created_at.gt.\(time),and(created_at.eq.\(time),id.gt.20000000-0000-4000-8000-000000000001))"
      )
      return (200, "[\(Self.live)]")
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
