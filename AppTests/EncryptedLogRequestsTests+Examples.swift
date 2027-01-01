import Core
import Foundation
import Supabase
import Synchronization
import Testing

extension EncryptedLogRequestsTests {
  // MARK: The server's own examples

  @Test func everyAnswerAndRefusalIsUnderstood() async throws {
    for example in try LogServerExample.all(keyCheck: key.check) {
      let status = example.widget?.status ?? (example.refusal == nil ? 200 : 400)
      let hasBody = status == 200 || example.refusal != nil
      let body =
        hasBody ? try JSONEncoder().encode(example.refusal ?? example.answer ?? .null) : Data()
      let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        (
          body,
          HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
      }
      do {
        let answer = try await ask(example, fetch)
        #expect(example.refusal == nil && status == 200, "\(example.name)")
        #expect(answer == readable(example.answer ?? .null), "\(example.name)")
      } catch let error as LogRequestFailure {
        #expect(error == expected(example.refusal), "\(example.name)")
        #expect(error.isRefusal == (error != .signedOut), "\(example.name)")
      } catch let error as URLError {
        let code: URLError.Code = status == 401 ? .userAuthenticationRequired : .badServerResponse
        #expect(error.code == code && status != 200, "\(example.name)")
      }
    }
  }

  private func expected(_ refusal: AnyJSON?) -> LogRequestFailure? {
    switch refusal?.objectValue?["message"]?.stringValue {
    case "Active membership required": .notInLog
    case "Sign in with Apple required": .signedOut
    case "Invalid invite": .invalidInvite
    case "Missing value": .missingValue
    case "Already used": .alreadyUsed
    case "Invalid key check", "Invalid box": .refusedValue
    case "This account has reached its limit": .limitReached
    default: nil
    }
  }

  /// Without the boxes, which hold no real content here.
  private func readable(_ json: AnyJSON) -> AnyJSON {
    switch json {
    case .object(let fields):
      .object(
        fields.filter { !["name_box", "box"].contains($0.key) }.mapValues(readable))
    case .array(let items): .array(items.map(readable))
    default: json
    }
  }

  /// Sends the example's request and writes what the app understood in the server's words.
  private func ask(
    _ example: LogServerExample,
    _ fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
  ) async throws -> AnyJSON {
    let requests = EncryptedLogRequests(
      accountID: anna, url: PretendLogServer.url, fetch: fetch)
    let (logID, nonce) = (key.logID, UUID())
    switch example.call ?? example.read {
    case "start_log": return json(try await requests.start(key, name: "Anna", nonce: nonce))
    case "look_at_invite":
      let found = try await requests.look(at: invite)
      #expect(found.isAlreadyIn == example.name.hasSuffix("already in the log"))
      #expect(found.ownName(anna, with: checked) == (found.isAlreadyIn ? .unknown : nil))
      return ["log_id": id(found.logID), "key_check": bytes(try found.checked(key).key.check)]
    case "join_log":
      return json(
        try await requests.join(checked, invite: invite, name: "Ben", nonce: nonce))
    case "my_logs": return .array(try await requests.myLogs().map(json))
    case "my_log_by_nonce": return try await requests.myLog(nonce: nonce).map(json) ?? .null
    case "log_status":
      let asked = example.with?.objectValue?["log_id"]?.stringValue.flatMap(UUID.init(uuidString:))
      let log = try #require(asked)
      return ["log_id": id(log), "status": .string(try await requests.status(of: log).rawValue)]
    case "log_people":
      let people = try await requests.people(in: logID).map { person -> AnyJSON in
        #expect(person.name(with: checked) == .unknown)
        return [
          "user_id": id(person.userID), "caregiver_id": id(person.caregiverID),
          "role": .string(person.role.rawValue),
        ]
      }
      return ["log_id": id(logID), "people": .array(people)]
    case "add_upload":
      let upload = example.answer?.objectValue?["id"]?.stringValue.flatMap(UUID.init(uuidString:))
      let sent = upload ?? uploadID
      let answer = try await requests.add(sealed(sent), seen: nil, widget: nil, with: checked)
      return [
        "log_id": id(logID), "id": id(sent), "upload": .string(answer.upload.rawValue),
        "widget_box": .string(answer.widgetBox.rawValue),
      ]
    case "put_widget_box":
      let answer = try await requests.putWidgetBox(content, through: uploadID, with: checked)
      return ["log_id": id(logID), "widget_box": .string(answer.rawValue)]
    case "uploads": return try await rows(example, requests)
    default: return try await widget(fetch)
    }
  }

  /// The two rows are one page. Asking for the newest row would need an answer of its own.
  private func rows(
    _ example: LogServerExample, _ requests: EncryptedLogRequests
  ) async throws -> AnyJSON {
    guard let rows = example.answer?.arrayValue, let last = rows.last else {
      return .array(try await requests.uploads(after: nil, with: checked).uploads.map { _ in [] })
    }
    let answers = [AnyJSON.array([last]), .array(rows)]
    let next = Mutex(0)
    let pages = EncryptedLogRequests(accountID: anna, url: PretendLogServer.url) { request in
      let page = next.withLock { number in
        defer { number += 1 }
        return answers[number]
      }
      return (
        try JSONEncoder().encode(page),
        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      )
    }
    let reading = try await pages.uploads(after: nil, with: checked)
    #expect(reading.uploads.allSatisfy { $0 == ArrivedUpload(unreadableAt: $0.position) })
    return .array(
      reading.uploads.map {
        [
          "log_id": id(key.logID), "id": id($0.position.id),
          "created_at": .string(
            PretendLogServer.State.timestamp(
              Int64(($0.position.createdAt.timeIntervalSince1970 * 1_000_000).rounded()))),
        ]
      })
  }

  private func widget(
    _ fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
  ) async throws -> AnyJSON {
    var access = LogSampleAccess.make(log: key.logID)
    access.widgetValue = key.widgetValue.withUnsafeBytes { Data($0) }
    let answer = try await WidgetLogRequest.fetch(access, fetch: fetch)
    #expect(answer.content == nil)
    return [
      "upload_id": answer.upload.map(id) ?? .null,
      "uploaded_at_ms": answer.uploadedAt.map {
        .integer(Int(($0.timeIntervalSince1970 * 1000).rounded()))
      } ?? .null,
    ]
  }

  private func id(_ id: UUID) -> AnyJSON { .string(id.uuidString.lowercased()) }
  private func bytes(_ data: Data) -> AnyJSON { .string("\\x" + data.hex) }

  private func json(_ log: EncryptedLog) -> AnyJSON {
    #expect(log.others.allSatisfy { $0.name(with: checked) == .unknown })
    return [
      "log_id": id(log.logID), "key_check": bytes(log.keyCheck),
      "caregiver_id": id(log.caregiverID),
      "started_at_ms": .integer(Int((log.startedAt.timeIntervalSince1970 * 1000).rounded())),
      "others": .array(log.others.map { ["user_id": id($0.userID)] }),
    ]
  }
}
