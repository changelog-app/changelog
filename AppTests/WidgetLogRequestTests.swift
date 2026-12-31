import CryptoKit
import Foundation
import Security
import Testing

@testable import Core

struct WidgetLogRequestTests {
  private let key = LogKeySample.key
  private let content = WidgetContent(events: [], now: .now, calendar: .current)!
  private let upload = UUID()

  private func access(_ value: Data?) -> WidgetCredentials.Access {
    var access = LogSampleAccess.make(log: key.logID)
    access.widgetValue = value
    return access
  }

  private var value: Data { Data(hex: LogKeySample.widgetValue) }

  private func box(through id: UUID, with key: LogKey = LogKeySample.key) throws -> Data {
    try LogBox.seal(JSONEncoder().encode(content), as: .widget(through: id), with: key)
  }

  private func answer(_ box: Data?, status: Int = 200) -> WidgetLogRequest.Fetch {
    let box = box.map { #""\\x\#($0.hex)""# } ?? "null"
    let body = """
      {"upload_id":"\(upload.uuidString.lowercased())","uploaded_at_ms":1798761602000,"box":\(box)}
      """
    return { request in
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (status == 200 ? Data(body.utf8) : Data(), response)
    }
  }

  @Test func asksForTheNewAnswerAndOpensTheBox() async throws {
    let reply = answer(try box(through: upload))
    let found = try await WidgetLogRequest.fetch(access(value)) { request in
      #expect(
        request.url?.absoluteString == "https://pretend.invalid/functions/v1/widget-summary?v=2")
      #expect(request.httpMethod == "GET" && request.httpBody == nil)
      #expect(request.timeoutInterval == 5)
      let key = String(repeating: "-_v7", count: 10) + "-_s"
      #expect(request.allHTTPHeaderFields == ["x-widget-key": key])
      return try await reply(request)
    }
    #expect(found.upload == upload)
    #expect(found.uploadedAt == Date(timeIntervalSince1970: 1_798_761_602))
    #expect(found.content == content)
  }

  @Test func aBoxThatDoesntOpenIsNoBox() async throws {
    let other = try #require(LogKey(logID: key.logID, bytes: Data(count: 32)))
    let boxes = [
      nil, try box(through: UUID()), try box(through: upload, with: other), Data([2, 0]),
      // Opens, but holds no content.
      try LogBox.seal(Data("{}".utf8), as: .widget(through: upload), with: key),
    ]
    for box in boxes {
      let found = try await WidgetLogRequest.fetch(access(value), fetch: answer(box))
      #expect(found.upload == upload)
      #expect(found.content == nil)
    }
    let without = try await WidgetLogRequest.fetch(
      access(nil), fetch: answer(try box(through: upload)))
    #expect(without.content == nil)
  }

  @Test func otherStatusesAndAddresses() async throws {
    for (status, code) in [
      (401, URLError.Code.userAuthenticationRequired), (302, .badServerResponse),
      (502, .badServerResponse),
    ] {
      await #expect(throws: URLError(code)) {
        try await WidgetLogRequest.fetch(access(value), fetch: answer(nil, status: status))
      }
    }
    let plain = WidgetCredentials.Access(
      device: UUID(), user: UUID(), log: UUID(), join: UUID(),
      endpoint: URL(string: "http://pretend.invalid")!, key: LogSampleAccess.key)
    await #expect(throws: URLError(.badURL)) {
      try await WidgetLogRequest.fetch(plain, fetch: answer(nil))
    }
  }

  @Test func followsNoRedirect() async throws {
    let session = WidgetLogRequest.session
    #expect(session.configuration.timeoutIntervalForResource == 5)
    let delegate = try #require(session.delegate as? any URLSessionTaskDelegate)
    let address = try #require(URL(string: "https://pretend.invalid"))
    let response = try #require(
      HTTPURLResponse(url: address, statusCode: 302, httpVersion: nil, headerFields: nil))
    let next = await withCheckedContinuation { continuation in
      delegate.urlSession?(
        session, task: session.dataTask(with: address), willPerformHTTPRedirection: response,
        newRequest: URLRequest(url: address)
      ) { continuation.resume(returning: $0) }
    }
    #expect(next == nil)
  }

  @Test func theWidgetValueOpensNoUploadAndNoName() throws {
    let value = SymmetricKey(data: value)
    let purposes: [LogBox.Purpose] = [
      .upload(id: LogKeySample.uploadID), .name(account: LogKeySample.account),
    ]
    for purpose in purposes {
      let box = try LogBox.seal(Data("Robin".utf8), as: purpose, with: key)
      #expect(try LogBox.open(box, as: purpose, with: key) == Data("Robin".utf8))
      #expect(throws: LogBox.Failure.damaged) {
        try LogBox.open(box, as: purpose, in: key.logID, using: value)
      }
      #expect(throws: LogBox.Failure.damaged) {
        try LogBox.open(box, as: .widget(through: upload), in: key.logID, using: value)
      }
    }
  }

  // MARK: The Keychain item

  /// One item, and what an update does to it.
  private final class Item {
    var bytes: Data?
    var updates = 0
    var calls: WidgetCredentials.Calls {
      WidgetCredentials.Calls(
        copy: { [self] _ in bytes.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil) },
        update: { [self] _, change in
          #expect((change as NSDictionary).count == 1)
          bytes = (change as NSDictionary)[kSecValueData] as? Data
          updates += 1
          return errSecSuccess
        })
    }
  }

  @Test func theItemGetsItsValueInPlace() throws {
    let before = access(nil)
    let item = Item()
    item.bytes = try JSONEncoder().encode(before)
    // As today's builds write and read it.
    #expect(String(bytes: item.bytes ?? Data(), encoding: .utf8)?.contains("widgetValue") == false)
    for _ in 1...2 {
      try WidgetCredentials.update(
        widgetValue: value, log: key.logID, calls: item.calls, eraseUnfinished: { false })
    }
    let after = try JSONDecoder().decode(
      WidgetCredentials.Access.self, from: try #require(item.bytes))
    var expected = before
    expected.widgetValue = value
    #expect(after == expected)
    #expect(item.updates == 1)
  }

  @Test func whatLeavesTheItemAlone() throws {
    let item = Item()
    func update(_ value: Data, log: UUID, erasing: Bool = false) throws {
      try WidgetCredentials.update(
        widgetValue: value, log: log, calls: item.calls, eraseUnfinished: { erasing })
    }
    #expect(throws: CocoaError.self) { try update(value, log: key.logID) }
    item.bytes = try JSONEncoder().encode(access(nil))
    #expect(throws: CocoaError.self) { try update(value, log: UUID()) }
    #expect(throws: CocoaError.self) { try update(value.dropLast(), log: key.logID) }
    #expect(throws: CocoaError.self) { try update(value, log: key.logID, erasing: true) }
    #expect(item.updates == 0)
  }
}
