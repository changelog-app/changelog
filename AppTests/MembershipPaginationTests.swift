import Foundation
import Supabase
import XCTest

final class MembershipPaginationTests: XCTestCase {
  func testLeftoverLookupAndDeleteNeverReachAnActiveSharedLog() async throws {
    let caller = UUID()
    let log = UUID()
    let url = try XCTUnwrap(URL(string: "https://example.invalid/rest/v1"))
    let database = PostgrestClient(url: url) { request in
      let target = try XCTUnwrap(request.url)
      XCTAssertEqual(target.path, "/rest/v1/logs")
      let query = URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let filters = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
      XCTAssertEqual(filters["owner_id"], "eq.\(caller.uuidString)")
      XCTAssertEqual(filters["or"], "(ended_at.not.is.null,practice.is.true)")
      var row = "{\"id\":\"\(log.uuidString)\""
      if request.httpMethod == "GET" {
        XCTAssertEqual(filters["select"], "id,practice,ended_at")
        row += #","practice":true,"ended_at":null"#
      } else {
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(filters["id"], "eq.\(log.uuidString)")
      }
      let response = try XCTUnwrap(
        HTTPURLResponse(url: target, statusCode: 200, httpVersion: nil, headerFields: nil))
      return (Data("[\(row)}]".utf8), response)
    }
    let endpoint = PostgrestMembership(database: database, caller: caller, practice: false)
    let logs = try await endpoint.leftoverLogs()
    XCTAssertEqual(logs, [LeftoverLog(id: log, practice: true, endedAt: nil)])
    try await endpoint.deleteLeftoverLog(logID: log)
  }

  @MainActor
  func testFetchLinesCarriesCursorAndScopeAcrossPages() async throws {
    let logID = UUID()
    let server = PageServer(logID: logID)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/rest/v1"))
    let database = PostgrestClient(url: url) { request in
      try await server.respond(to: request)
    }

    let lines = try await LiveMembershipClient().fetchLines(logID: logID, using: database)

    XCTAssertEqual(lines, (1...501).map { "line-\($0)" })
    let pages = await server.pageCount
    XCTAssertEqual(pages, 3)
  }
}

private actor PageServer {
  let logID: UUID
  private(set) var pageCount = 0

  init(logID: UUID) { self.logID = logID }

  func respond(to request: URLRequest) throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    if url.path == "/rest/v1/rpc/membership_status" {
      return (Data(#""active""#.utf8), response)
    }
    XCTAssertEqual(url.path, "/rest/v1/events")
    XCTAssertEqual(request.httpMethod, "GET")
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let start: Int
    switch pageCount {
    case 0: start = 1
    case 1: start = 501
    case 2: start = 502
    default: throw URLError(.badServerResponse)
    }
    pageCount += 1
    var expected = [
      URLQueryItem(name: "select", value: "id,line,logs!inner(practice)"),
      URLQueryItem(name: "log_id", value: "eq.\(logID.uuidString)"),
      URLQueryItem(name: "logs.practice", value: "eq.false"),
      URLQueryItem(name: "order", value: "id.asc.nullslast"),
      URLQueryItem(name: "limit", value: "500"),
    ]
    if start > 1 { expected.append(URLQueryItem(name: "id", value: "gt.\(rowID(start - 1))")) }
    XCTAssertEqual(Set(query), Set(expected))
    let rows = (start..<min(start + 500, 502)).map { ["id": rowID($0), "line": "line-\($0)"] }
    return (try JSONEncoder().encode(rows), response)
  }

  private func rowID(_ index: Int) -> String {
    String(format: "00000000-0000-4000-8000-%012d", index)
  }
}
