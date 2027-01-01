import Foundation
import Supabase
import Synchronization
import Testing

@testable import Core

struct EncryptedLogRequestsTests {
  private let server = PretendLogServer()
  let anna = LogServerExample.accounts["Anna"]!
  let key = LogKey(logID: LogServerExample.logID, bytes: LogKeySample.bytes)!
  let invite = LogKeyCode.Invite(serverCode: "0123456789abcdef0123456789abcdef")!
  let uploadID = LogServerExample.id("30000000", 1)
  let content = WidgetContent(events: [], now: .now, calendar: .current)!

  var checked: CheckedLogKey { CheckedLogKey(starting: key) }
  private var requests: EncryptedLogRequests { LogTestPhone.requests(server, account: anna) }
  func sealed(_ id: UUID) -> SealedUpload {
    SealedUpload(logID: key.logID, id: id, box: Data(), entries: [])
  }

  private func failure(_ run: () async throws -> Void) async -> LogRequestFailure? {
    do {
      try await run()
      return nil
    } catch { return error as? LogRequestFailure }
  }

  // MARK: Answers that must not count

  @Test func answersAboutAnotherLogStopTheRequest() async throws {
    let phone = LogTestPhone(server, account: anna)
    let started = try await phone.membership.start(name: "Anna", nonce: phone.nonce)
    let (key, logID) = (started.key, started.log.logID)
    let upload = try #require(
      try PackedUploads([[LogSampleLines.diaper()]], with: key).uploads.first)
    let requests = phone.requests
    _ = try await requests.add(upload, seen: nil, widget: nil, with: key)
    let invite = server.invite(to: logID)
    let asking: [(String, () async throws -> Void)] = [
      ("start", { _ = try await requests.start(key.key, name: "Anna", nonce: phone.nonce) }),
      ("look", { _ = try await requests.look(at: invite).checked(key.key) }),
      ("status", { _ = try await requests.status(of: logID) }),
      ("people", { _ = try await requests.people(in: logID) }),
      ("add", { _ = try await requests.add(upload, seen: nil, widget: nil, with: key) }),
      ("box", { _ = try await requests.putWidgetBox(content, through: upload.id, with: key) }),
      ("uploads", { _ = try await requests.uploads(after: nil, with: key) }),
      (
        "join",
        { _ = try await requests.join(key, invite: invite, name: "Anna", nonce: phone.nonce) }
      ),
      ("delete", { try await requests.deleteLog(logID) }),
    ]
    let own = logID.uuidString.lowercased()
    let other = UUID().uuidString.lowercased()
    for (name, ask) in asking {
      server.fail(server.requests.count + 1, .change { Self.replace(own, with: other, in: $0) })
      #expect(await failure(ask) == .otherLog, "\(name)")
    }
  }

  private static func replace(_ old: String, with new: String, in json: AnyJSON) -> AnyJSON {
    switch json {
    case .string(old): .string(new)
    case .object(let fields): .object(fields.mapValues { replace(old, with: new, in: $0) })
    case .array(let items): .array(items.map { replace(old, with: new, in: $0) })
    default: json
    }
  }

  @Test func anotherKeyCheckStopsStartAndJoin() async throws {
    server.fail(
      1,
      .change { answer in
        var fields = answer.objectValue ?? [:]
        fields["key_check"] = .string("\\x" + Data(count: 32).hex)
        return .object(fields)
      })
    let failure = await failure { _ = try await requests.start(key, name: "Anna", nonce: UUID()) }
    #expect(failure == .wrongKey)
  }

  @Test func unknownAnswersAreNeverSuccess() async {
    for answer: AnyJSON in [.null, [], ["log_id": .string(key.logID.uuidString)], "removed"] {
      server.fail(server.requests.count + 1, .change { _ in answer })
      #expect(
        await failure { _ = try await requests.status(of: key.logID) } == .invalidAnswer)
    }
  }

  @Test func failuresByStatusAndCode() {
    func failure(_ status: Int, _ code: String?, _ message: String = "x") -> LogRequestFailure {
      let body = code.map { #"{"code":"\#($0)","message":"\#(message)"}"# } ?? "<html>"
      return LogRequestFailure(status: status, answer: Data(body.utf8))
    }
    #expect(failure(401, nil) == .signedOut)
    #expect(failure(401, "PGRST301") == .signedOut)
    #expect(failure(503, "PGRST001") == .unavailable)
    #expect(failure(502, nil) == .unavailable)
    #expect(failure(500, "57014") == .unavailable)
    #expect(failure(408, nil) == .unavailable && failure(429, nil) == .unavailable)
    #expect(failure(500, "54000") == .limitReached)
    #expect(failure(404, nil) == .unknown(code: "HTTP 404"))
    #expect(failure(400, "99999") == .unknown(code: "99999"))
    #expect(failure(403, "42501", "permission denied") == .unknown(code: "42501"))
  }

  @Test func noConnectionAndNoAnswer() async {
    server.fail(1, .offline)
    server.fail(2, .late(before: 99))
    server.fail(3, .loseAnswer)
    var failures: [LogRequestFailure?] = []
    for _ in 1...3 { failures.append(await failure { _ = try await requests.myLogs() }) }
    #expect(failures == [.offline, .unavailable, .offline])
    #expect(server.requests.count == 3)
  }

  // MARK: One account

  @Test func anotherAccountOrAnEraseStopsBeforeAndAfter() async throws {
    // Asked before, then before and after the network, and once more at the end.
    for open in 0..<5 {
      let left = Mutex(open)
      let requests = LogTestPhone.requests(server, account: anna) {
        try left.withLock { left in
          left -= 1
          if left < 0 { throw LogRequestFailure.otherAccount }
        }
      }
      let sent = server.requests.count
      #expect(await failure { _ = try await requests.myLogs() } == .otherAccount, "\(open)")
      #expect(server.requests.count - sent == (open < 3 ? 0 : 1), "\(open)")
    }
    let server = server
    let erasing = EncryptedLogRequests(
      accountID: anna, url: PretendLogServer.url, erasing: { true },
      fetch: { try await server.fetch($0) })
    await #expect(throws: CancellationError.self) { try await erasing.myLogs() }
  }

  // MARK: Names

  @Test func namesHave1To40Characters() async throws {
    let longest = String(repeating: "👶", count: 40)
    #expect(LogName.checked("  Robin \n") == "Robin")
    #expect(LogName.checked(longest) == longest)
    for name in ["", " \n ", String(repeating: "a", count: 41)] {
      #expect(LogName.checked(name) == nil)
      #expect(
        await failure { _ = try await requests.start(key, name: name, nonce: UUID()) }
          == .invalidName)
    }
    #expect(server.requests.isEmpty)
    let box = try LogName.seal(longest, of: anna, with: checked)
    #expect(LogName(opening: box, of: anna, with: checked) == .known(longest))
  }

  @Test func namesThatDontOpenAreUnknown() throws {
    func name(_ content: String) throws -> LogName {
      let box = try LogBox.seal(Data(content.utf8), as: .name(account: anna), with: key)
      return LogName(opening: box, of: anna, with: checked)
    }
    #expect(try name(" Robin ") == .known("Robin"))
    #expect(try name(String(repeating: "a", count: 41)) == .unknown)
    #expect(try name(" ") == .unknown)
    // Someone else's box, moved by the server.
    let robin = try LogName.seal("Robin", of: UUID(), with: checked)
    #expect(LogName(opening: robin, of: anna, with: checked) == .unknown)
    #expect(LogName(opening: nil, of: anna, with: checked) == .unknown)
    #expect(LogName(opening: Data([2]), of: anna, with: checked) == .unknown)
  }

  @Test func peopleHaveTheirNames() async throws {
    let phone = LogTestPhone(server, account: anna)
    let started = try await phone.membership.start(name: " Robin ", nonce: phone.nonce)
    let ben = LogServerExample.accounts["Ben"]!
    let joined = try await LogTestPhone.requests(server, account: ben).join(
      started.key, invite: server.invite(to: started.log.logID), name: "Sage", nonce: UUID())
    #expect(joined.others.map { $0.name(with: started.key) } == [.known("Robin")])
    let people = try await phone.requests.people(in: started.log.logID)
    #expect(people.map { $0.name(with: started.key) } == [.known("Robin"), .known("Sage")])
    #expect(people.map(\.role) == [.owner, .member])
    let invite = server.invite(to: started.log.logID)
    let look = try await phone.requests.look(at: invite)
    #expect(look.ownName(anna, with: started.key) == .known("Robin"))
  }

  // MARK: Widget boxes

  @Test func tooMuchForAWidgetBoxDoesntHoldUpTheUpload() async throws {
    let phone = LogTestPhone(server, account: anna)
    let started = try await phone.membership.start(name: "Anna", nonce: phone.nonce)
    // Real content has 48 marks at most and always fits.
    let mark: AnyJSON = ["at_ms": 1_798_800_000_000, "kind": "bottle", "ml": 120]
    var fields = try JSONDecoder().decode(
      [String: AnyJSON].self, from: JSONEncoder().encode(content))
    fields["marks"] = .array(Array(repeating: mark, count: 200))
    let large = try JSONDecoder().decode(WidgetContent.self, from: JSONEncoder().encode(fields))
    #expect(try JSONEncoder().encode(large).count > 8192)
    let packed = try PackedUploads([[LogSampleLines.diaper()]], with: started.key)
    let upload = try #require(packed.uploads.first)
    let answer = try await phone.requests.add(upload, seen: nil, widget: large, with: started.key)
    #expect(answer == LogUploadAnswer(upload: .stored, widgetBox: .notTaken))
    let failure = await failure {
      _ = try await phone.requests.putWidgetBox(large, through: upload.id, with: started.key)
    }
    #expect(failure == .tooLong)
  }
}
