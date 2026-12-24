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
  func testJoinReadsEverythingInServerOrderOrNothing() async throws {
    let logID = UUID()
    let url = try XCTUnwrap(URL(string: "https://example.invalid/rest/v1"))
    for (count, failing) in [(0, false), (501, false), (501, true)] {
      let server = PageServer(logID: logID, count: count, failsSecondPage: failing)
      let database = PostgrestClient(
        url: url, fetch: { try await server.respond(to: $0) }, retryEnabled: false)
      do {
        let lines = try await LiveMembershipClient().fetchLines(logID: logID, using: database)
        XCTAssertFalse(failing)
        XCTAssertEqual(lines, (0..<count).map(server.line))
      } catch {
        XCTAssertTrue(failing)
      }
      let pages = await server.pageCount
      XCTAssertEqual(pages, count == 0 ? 0 : 2)
    }
  }
}

private actor PageServer {
  let logID: UUID
  let count: Int
  let failsSecondPage: Bool
  private(set) var pageCount = 0

  init(logID: UUID, count: Int, failsSecondPage: Bool) {
    self.logID = logID
    self.count = count
    self.failsSecondPage = failsSecondPage
  }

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
    var expected = [
      URLQueryItem(name: "select", value: "id,line,log_id,created_at"),
      URLQueryItem(name: "log_id", value: "eq.\(logID.uuidString)"),
    ]
    guard query.contains(URLQueryItem(name: "limit", value: "500")) else {
      expected += [
        URLQueryItem(name: "order", value: "created_at.desc.nullslast,id.desc.nullslast"),
        URLQueryItem(name: "limit", value: "1"),
      ]
      XCTAssertEqual(Set(query), Set(expected))
      return (try rows(count == 0 ? 0..<0 : count - 1..<count), response)
    }
    let start = pageCount * 500
    pageCount += 1
    if failsSecondPage, pageCount == 2 { throw URLError(.networkConnectionLost) }
    expected += [
      URLQueryItem(name: "order", value: "created_at.asc.nullslast,id.asc.nullslast"),
      URLQueryItem(name: "limit", value: "500"),
      URLQueryItem(name: "created_at", value: "lte.\(time(count - 1))"),
    ]
    if start > 0 {
      let last = time(start - 1)
      let filter = "created_at.gt.\(last),and(created_at.eq.\(last),id.gt.\(rowID(start - 1)))"
      expected.append(URLQueryItem(name: "or", value: "(\(filter))"))
    }
    XCTAssertEqual(Set(query), Set(expected))
    return (try rows(start..<min(start + 500, count)), response)
  }

  private func rows(_ indexes: Range<Int>) throws -> Data {
    try JSONEncoder().encode(
      indexes.map {
        [
          "id": rowID($0), "line": line($0), "log_id": logID.uuidString,
          "created_at": time($0).replacing("Z", with: "+00:00"),
        ]
      })
  }

  nonisolated func line(_ index: Int) -> String { #"{"id":"\#(rowID(index))"}"# }

  private func time(_ index: Int) -> String {
    String(format: "2026-12-18T09:13:24.%06dZ", 419_507 + index)
  }

  /// IDs run against the server's order. A reader that pages by ID skips rows.
  private nonisolated func rowID(_ index: Int) -> String {
    String(format: "00000000-0000-4000-8000-%012d", 900 - index)
  }
}
