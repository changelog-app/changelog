import Core
import Foundation
import Supabase
import Testing

/// What the server answers, from `supabase/tests/examples/encrypted_log.json`.
struct LogServerExample: Decodable {
  struct Widget: Decodable {
    let key: String
    let status: Int
  }

  let name: String
  let by: String?  // swiftlint:disable:this identifier_name
  let call: String?
  let with: AnyJSON?
  let read: String?
  let widget: Widget?
  let answer: AnyJSON?
  let refusal: AnyJSON?

  static let logID = UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
  static let accounts = Dictionary(
    uniqueKeysWithValues: ["Anna", "Ben", "Cleo", "without Apple"].enumerated().map {
      ($0.element, id("00000000", $0.offset + 1))
    })

  static func id(_ start: String, _ number: Int) -> UUID {
    UUID(uuidString: "\(start)-0000-4000-8000-\(String(format: "%012d", number))")!
  }

  static func all(keyCheck: Data = Data(repeating: 0x11, count: 32)) throws -> [Self] {
    struct File: Decodable { let examples: [LogServerExample] }
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "supabase/tests/examples/encrypted_log.json")
    var text = try String(contentsOf: file, encoding: .utf8)
    func box(_ byte: UInt8, _ count: Int) -> Data { [1] + Data(repeating: byte, count: count) }
    let fills: [(String, Data)] = [
      ("<key check>", keyCheck),
      ("<name of Anna>", box(0xA0, 284)),
      ("<name of Ben>", box(0xB0, 284)),
      ("<upload box>", box(0xCC, 2076)),
      ("<widget box>", box(0xDD, 8220)),
    ]
    for (name, bytes) in fills { text = text.replacing(name, with: "\\\\x" + bytes.hex) }
    return try JSONDecoder().decode(File.self, from: Data(text.utf8)).examples
  }
}

struct PretendLogServerTests {
  private static let start: Int64 = 1_798_761_600_123_000
  private let server = PretendLogServer()
  private let anna = LogServerExample.accounts["Anna"]!
  private let ben = LogServerExample.accounts["Ben"]!
  private let phoneKey = Data(repeating: 7, count: 32)

  /// In the file's order, each on what the ones before left behind.
  @Test func answersLikeTheExamples() async throws {
    let examples = try LogServerExample.all()
    #expect(examples.count > 50)
    for example in examples {
      prepare(example.name)
      if example.widget?.status == 502 { server.fail(server.requests.count + 1, .status(502)) }
      let (data, response) = try await server.fetch(request(example))
      let status = (response as? HTTPURLResponse)?.statusCode
      if let widget = example.widget {
        #expect(status == widget.status, "\(example.name)")
      } else {
        #expect((status == 200) == (example.refusal == nil), "\(example.name)")
      }
      let expected = example.refusal ?? example.answer ?? .null
      let answer = data.isEmpty ? .null : try JSONDecoder().decode(AnyJSON.self, from: data)
      #expect(answer == expected, "\(example.name)")
    }
  }

  @Test func refusedRequestsChangeNothing() async throws {
    let phone = LogTestPhone(server, account: ben)
    let first = try await phone.membership.start(name: "Ben", nonce: phone.nonce)
    let other = LogTestPhone(server, account: anna)
    let second = try await other.membership.start(name: "Anna", nonce: other.nonce)
    let invite = server.invite(to: second.log.logID)
    // This nonce belongs to the first log, which only shows after the invite was used.
    await #expect(throws: LogRequestFailure.alreadyUsed) {
      try await phone.requests.join(second.key, invite: invite, name: "Ben", nonce: phone.nonce)
    }
    #expect(server.state.invites[invite.serverCode]?.consumedBy == nil)
    #expect(server.state.logs[second.log.logID]?.members.count == 1)
    #expect(try await phone.requests.myLogs().map(\.logID) == [first.log.logID])
  }

  @Test func peopleWhoComeBackGetANewCaregiverID() async throws {
    let owner = LogTestPhone(server, account: anna)
    let started = try await owner.membership.start(name: "Anna", nonce: owner.nonce)
    let logID = started.log.logID
    let requests = LogTestPhone.requests(server, account: ben)
    let first = try await requests.join(
      started.key, invite: server.invite(to: logID), name: "Ben", nonce: UUID())
    server.remove(ben, from: logID)
    #expect(try await requests.status(of: logID) == .removed)
    let second = try await requests.join(
      started.key, invite: server.invite(to: logID), name: "Ben", nonce: UUID())
    #expect(second.caregiverID != first.caregiverID)
  }

  // MARK: The examples' world

  private func code(_ number: Int) -> String { String(format: "%032d", number) }

  /// What the examples take for granted, right before the one with this name.
  private func prepare(_ name: String) {
    let (anna, ben, log, phoneKey) = (anna, ben, LogServerExample.logID, phoneKey)
    let other = LogServerExample.id("10000000", 100)
    let codes = (2...4).map(code)
    let otherCode = codes[1]
    server.change { state in
      func keepOneLog() { state.logs = state.logs.filter { $0.key == log } }
      func addLog(_ id: UUID) {
        let owner = PretendLogServer.Member(user: anna, caregiver: UUID(), nameBox: Data())
        state.logs[id] = .init(id: id, check: Data(count: 32), started: 0, members: [owner])
      }
      switch name {
      case "start_log: started":
        state.clock = Self.start
        state.withoutApple = [LogServerExample.id("00000000", 4)]
        state.caregiverIDs = (1...2).map { LogServerExample.id("40000000", $0) }
      case "start_log: account owns 50 logs":
        for number in 100..<149 { addLog(LogServerExample.id("10000000", number)) }
      case "look_at_invite: new to the log":
        keepOneLog()
        for code in codes + ["0123456789abcdef0123456789abcdef"] {
          state.invites[code] = .init(log: log, expires: Self.start * 2)
        }
      case "join_log: phone belongs to another log":
        addLog(other)
        state.invites[otherCode] = .init(log: other, expires: Self.start * 2)
      case "join_log: 200 phones on this log":
        keepOneLog()
        let used = state.phones.count { $0.user == ben }
        for _ in used..<200 { state.phones.insert(.init(log: log, user: ben, nonce: UUID())) }
      case "add_upload: stored, first one, widget box taken": state.clock = 1_798_761_601_234_567
      case "add_upload: there already": state.clock = 1_798_761_602_000_000
      case "add_upload: account is full": state.full = [ben]
      case "widget-summary: newer upload than the box covers":
        state.widgetKeys[phoneKey] = (ben, log)
      case "put_widget_box: account is full and the log has no widget box yet":
        state.logs[log]?.widgetBox = nil
      case "widget-summary: nothing uploaded yet":
        addLog(other)
        state.widgetKeys[phoneKey] = (anna, other)
      default: break
      }
    }
  }

  private func request(_ example: LogServerExample) throws -> URLRequest {
    let url = PretendLogServer.url
    if let widget = example.widget {
      var request = URLRequest(
        url: url.appending(path: "functions/v1/widget-summary")
          .appending(queryItems: [URLQueryItem(name: "v", value: "2")]))
      let key = widget.key == "unknown" ? Data(count: 32) : phoneKey
      let text = key.base64EncodedString().replacing("=", with: "")
      request.setValue(text, forHTTPHeaderField: "x-widget-key")
      return request
    }
    var request: URLRequest
    if let table = example.read {
      let query = [
        URLQueryItem(name: "select", value: "log_id,id,box,created_at"),
        URLQueryItem(name: "log_id", value: "eq.\(LogServerExample.logID)"),
        URLQueryItem(name: "order", value: "created_at"),
      ]
      request = URLRequest(
        url: url.appending(path: "rest/v1/\(table)").appending(queryItems: query))
    } else {
      request = URLRequest(url: url.appending(path: "rest/v1/rpc/\(try #require(example.call))"))
      request.httpMethod = "POST"
      request.httpBody = try JSONEncoder().encode(example.with)
    }
    let account = try #require(example.by.flatMap { LogServerExample.accounts[$0] })
    request.setValue("Bearer \(account)", forHTTPHeaderField: "Authorization")
    return request
  }
}
