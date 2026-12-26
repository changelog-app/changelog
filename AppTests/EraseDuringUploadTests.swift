#if DEBUG
  import Core
  import Foundation
  import Synchronization
  import Testing

  struct EraseDuringUploadTests {
    /// The pass is past its membership check when the erase starts.
    @Test(arguments: [true, false])
    func eraseStartedDuringTheEnrollmentCheckSendsNoEntry(erasing: Bool) async throws {
      let id = UUID().uuidString
      let caregiver = UUID()
      let scope = SyncScope(accountID: UUID(), logID: UUID(), practice: false)
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [EnrolledServer.self]
      let transport = SupabaseSyncTransport(
        scope: scope, caregiverID: caregiver,
        url: try #require(URL(string: "https://example.invalid/\(id)/\(caregiver)")),
        network: URLSession(configuration: config),
        erasing: { erasing && EnrolledServer.requests.withLock { $0[id] != nil } })
      let event = CareEvent(kind: .diaper(.wet), by: caregiver)
      let line = try #require(String(data: JSONEncoder().encode(event), encoding: .utf8))
      await #expect(throws: (any Error).self) { try await transport.upload([line], scope: scope) }
      let methods = EnrolledServer.requests.withLock { $0[id] }
      #expect(methods == (erasing ? ["GET"] : ["GET", "POST"]))
    }
  }

  /// Confirms the enrollment and refuses every entry.
  private final class EnrolledServer: URLProtocol {
    static let requests = Mutex([String: [String]]())

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      guard let url = request.url, let method = request.httpMethod,
        let response = HTTPURLResponse(
          url: url, statusCode: method == "GET" ? 200 : 503, httpVersion: nil, headerFields: nil)
      else { return }
      Self.requests.withLock { $0[url.pathComponents[1], default: []].append(method) }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(
        self, didLoad: Data(#"[{"caregiver_id":"\#(url.pathComponents[2])"}]"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }
#endif
