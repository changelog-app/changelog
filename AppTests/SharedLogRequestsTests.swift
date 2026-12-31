#if DEBUG
  import Foundation
  import Supabase
  import Synchronization
  import XCTest

  @testable import Core

  /// What the app sends for a shared log, recorded before practice sharing and its code went.
  @MainActor
  final class SharedLogRequestsTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_767_614_400)
    private var zone = NSTimeZone.default

    override func setUp() async throws {
      zone = NSTimeZone.default
      NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "UTC"))
      SharedLogServer.state.withLock { $0 = .init() }
    }

    override func tearDown() async throws { NSTimeZone.default = zone }

    func testCreateLogEditDeleteStopAndBirthDate() async throws {
      let phone = try phone()
      defer { try? FileManager.default.removeItem(at: phone.directory) }
      let old = CareEvent(date: noon - 600, kind: .bottle(amount: nil))
      try await phone.journal.append(old)

      phone.flow.startCreate()
      await phone.flow.submit(name: "Robin")
      await phone.flow.makeInvite()
      let member = try XCTUnwrap(phone.flow.liveMembership)
      check("create", Self.create)

      let session = try session(phone, member)
      try await session.synchronize()
      check("first pass", Self.firstPass)

      func log(_ minutes: Double, _ kind: CareEvent.Kind) async throws -> CareEvent {
        let event = CareEvent(date: noon + minutes * 60, kind: kind, by: member.join)
        let outcome = try await phone.journal.append(event)
        XCTAssertEqual(outcome, .saved)
        try await session.synchronize()
        return event
      }
      let wet = try await log(-30, .diaper(.wet))
      check("log", Self.log)
      _ = try await log(
        -20,
        .correction(entryID: wet.id, replacement: .diaper(date: noon - 1500, kind: .dirty)))
      check("edit", Self.edit)
      _ = try await log(-10, .correction(entryID: wet.id, replacement: nil))
      check("delete", Self.delete)
      let start = try await log(-9, .nursingStart(side: .left))
      check("start a timer", Self.start)
      _ = try await log(-1, .nursingStop(startID: start.id))
      check("stop the timer", Self.stop)
      try await phone.journal.changeBirthDetails(
        .birthDate(XCTUnwrap(BirthDate(text: "2026-01-02"))))
      try await session.synchronize()
      check("birth date", Self.birthDate)
    }

    func testJoinAndAdd() async throws {
      let phone = try phone()
      defer { try? FileManager.default.removeItem(at: phone.directory) }
      try await phone.journal.append(CareEvent(date: noon - 600, kind: .bottle(amount: nil)))
      SharedLogServer.state.withLock { $0.status = "active" }
      await phone.flow.refresh()
      await phone.flow.scan(String(repeating: "A", count: 32))
      await phone.flow.submit(name: "Sage")
      guard case .choice = phone.flow.page else { return XCTFail("Expected Add or Archive") }
      check("join", Self.join)
      await phone.flow.choose(.add)
      check("add", Self.add)
      let session = try session(phone, XCTUnwrap(phone.flow.liveMembership))
      try await session.synchronize()
      check("first pass", Self.joinedPass)
    }

    private struct Phone {
      let directory: URL
      let journal: Journal
      let flow: CaregiverFlow
    }

    private let url = URL(string: "https://example.invalid/rest/v1")!

    private func network() -> URLSession {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [SharedLogServer.self]
      return URLSession(configuration: configuration)
    }

    private func phone() throws -> Phone {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      let user = UUID()
      SharedLogServer.state.withLock { $0.user = user }
      let network = network()
      let database = PostgrestClient(
        url: url, fetch: { try await network.data(for: $0) }, retryEnabled: false)
      let journal = Journal(url: directory.appending(path: "events.jsonl"), now: { [noon] in noon })
      let flow = CaregiverFlow(
        account: SessionAccountService(
          state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
        client: LiveMembershipClient(user: user, database: database), directory: directory,
        project: "test", realJournal: journal, recoveryKey: { id, _, _ in id })
      return Phone(directory: directory, journal: journal, flow: flow)
    }

    private func session(
      _ phone: Phone, _ member: CaregiverFlow.LiveMembership
    ) throws -> SyncSession {
      try .live(
        journal: phone.journal,
        transport: SupabaseSyncTransport(
          scope: member.scope, caregiverID: member.join, url: url, network: network(),
          device: { member.user }),
        scope: member.scope, caregiverID: member.join)
    }

    private func check(_ step: String, _ expected: String, line: UInt = #line) {
      let sent = SharedLogServer.state.withLock { $0.takeRequests() }
      XCTAssertEqual(sent, expected, step, line: line)
    }
  }

  /// One log. Keeps the lines it gets and writes down every request.
  private final class SharedLogServer: URLProtocol {
    struct State {
      var user = UUID()
      var status = "owner"
      let log = UUID()
      let join = UUID()
      var isMember = false
      var rows: [(id: String, line: String)] = []
      private var requests: [String] = []
      private var names: [String: String] = [:]

      mutating func takeRequests() -> String {
        defer { requests = [] }
        return requests.joined(separator: "\n")
      }

      /// IDs by the order they first show up, whole times without their value.
      mutating func record(_ request: String) {
        var text = request
        for match in request.matches(of: /[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}/) {
          let id = String(match.output.0)
          let name = names[id.lowercased()] ?? "ID\(names.count + 1)"
          names[id.lowercased()] = name
          text = text.replacingOccurrences(of: id, with: id == id.lowercased() ? name : "\(name)U")
        }
        text = text.replacing(/[0-9]{13}/, with: "MS")
        requests.append(text.replacing(/[0-9-]{10}T[0-9:.]+Z/, with: "TIME"))
      }

      mutating func store(_ lines: [String]) {
        for line in lines {
          guard let id = try? SyncEventRecord.lineID(line).uuidString.lowercased(),
            !rows.contains(where: { $0.id == id })
          else { continue }
          rows.append((id, line))
        }
      }

      /// Newest first for the newest row, else in the order they came.
      func events(_ query: [String: String]) throws -> Any {
        let all = rows.enumerated().map { index, row in
          [
            "id": row.id, "line": row.line, "log_id": log.uuidString.lowercased(),
            "created_at": String(format: "2026-01-05T12:%02d:00.000001+00:00", index),
          ]
        }
        if query["limit"] == "1" { return Array(all.suffix(1)) }
        if let ids = query["id"] {
          return all.filter { ids.lowercased().contains($0["id"] ?? "-") }
        }
        guard let after = query["or"]?.lowercased(),
          let index = all.lastIndex(where: { after.contains($0["id"]!) })
        else { return all }
        return Array(all[(index + 1)...])
      }
    }

    static let state = Mutex(State())

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      do {
        let url = try XCTUnwrap(request.url)
        let body = body()
        let method = request.httpMethod ?? ""
        let reply = try Self.state.withLock { state in
          try JSONSerialization.data(
            withJSONObject: Self.answer(method, url, body, &state), options: .fragmentsAllowed)
        }
        let response = try XCTUnwrap(
          HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
      } catch {
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    private static func answer(
      _ method: String, _ url: URL, _ data: Data?, _ state: inout State
    ) throws -> Any {
      let body = try data.map { try JSONSerialization.jsonObject(with: $0) }
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let query = items.map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
      let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
      let text = try body.map {
        String(
          bytes: try JSONSerialization.data(withJSONObject: $0, options: options), encoding: .utf8)
          ?? ""
      }
      let path = url.path().replacingOccurrences(of: "/rest/v1/", with: "")
      state.record(
        [method, path, query, text ?? ""].filter { !$0.isEmpty }
          .joined(separator: " "))
      let params = body as? [String: Any]
      let membership: Any = ["log_id": state.log.uuidString, "join_id": state.join.uuidString]
      switch path {
      case "rpc/account_logs": return ["logs": [Any](), "was_in_log": false] as [String: Any]
      case "rpc/membership_for_caregiver": return state.isMember ? [membership] : []
      case "rpc/create_log", "rpc/accept_invite":
        state.isMember = true
        return state.log.uuidString
      case "rpc/create_invite":
        return ["code": String(repeating: "A", count: 32), "expires_at": "2026-01-06T12:00:00Z"]
      case "rpc/invite_member_name": return NSNull()
      case "rpc/membership_status": return state.status
      case "rpc/log_roster":
        let role = state.status == "owner" ? "owner" : "member"
        return [
          [
            "user_id": state.user.uuidString, "display_name": "Robin", "role": role,
            "join_id": state.join.uuidString,
          ]
        ]
      case "rpc/members_on_several_devices", "birth_details": return [Any]()
      case "members": return [["caregiver_id": state.join.uuidString]]
      case "events" where method == "GET":
        return try state.events(
          Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }))
      case "events":
        state.store((body as? [[String: String]] ?? []).compactMap { $0["line"] })
        return [Any]()
      case "rpc/add_events":
        state.store(params?["lines"] as? [String] ?? [])
        return true
      case "rpc/put_summary": return NSNull()
      case "rpc/put_birth_details":
        return try birthDetails(params?["changes"] as? [String: [String: Any]], log: state.log)
      default: throw URLError(.unsupportedURL)
      }
    }

    private static func birthDetails(_ changes: [String: [String: Any]]?, log: UUID) throws -> Any {
      let date = try XCTUnwrap(changes?["birth_date"])
      return [
        "log_id": log.uuidString, "revision": 1, "birth_date": date["value"] ?? NSNull(),
        "birth_date_id": date["id"] ?? NSNull(), "birth_date_wall": date["wall"] ?? NSNull(),
        "birth_date_counter": date["counter"] ?? NSNull(),
      ] as [String: Any]
    }

    private func body() -> Data? {
      if let data = request.httpBody { return data }
      guard let stream = request.httpBodyStream else { return nil }
      stream.open()
      defer { stream.close() }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
        data.append(contentsOf: buffer.prefix(count))
      }
      return data
    }
  }
#endif
