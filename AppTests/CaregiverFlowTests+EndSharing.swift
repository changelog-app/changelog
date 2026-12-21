#if DEBUG && canImport(Supabase)
  import Foundation
  import Supabase
  import Testing

  extension CaregiverFlowTests {
    @Test func lostEndReplyRetriesTheSameRPCWithoutCheckingStatus() async throws {
      let logID = UUID()
      let url = try #require(URL(string: "https://example.invalid/rest/v1"))
      let server = EndServer()
      let database = PostgrestClient(
        url: url, fetch: { try await server.respond(to: $0, logID: logID) }, retryEnabled: false)
      let endpoint = PostgrestMembership(database: database, caller: UUID(), practice: true)
      try await endpoint.endSharing(logID: logID)
      #expect(await server.attempts == 2)
    }

    private actor EndServer {
      private(set) var attempts = 0

      func respond(to request: URLRequest, logID: UUID) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        #expect(url.path == "/rest/v1/rpc/end_sharing")
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody)
        let params = try JSONDecoder().decode([String: AnyJSON].self, from: body)
        #expect(params == ["log_id": .string(logID.uuidString), "practice": .bool(true)])
        attempts += 1
        if attempts == 1 { throw URLError(.networkConnectionLost) }
        let response = try #require(
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(#""2026-12-21T08:30:00.000001+00:00""#.utf8), response)
      }
    }
  }
#endif
