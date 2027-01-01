import Core
import Foundation
import Supabase
import Testing

struct LogUploadsTests {
  private let server = PretendLogServer()

  /// The largest birth details line there is.
  private func largeLine(_ id: UUID = UUID()) -> String {
    let id = id.uuidString.lowercased()
    let line =
      #"{"v":2,"type":"birthDetails","changes":{"sex":{"id":"\#(id)","value":"girl","#
      + #""wall":1797000000000,"counter":0,"seen":[]}}}"#
    return line + String(repeating: " ", count: 32 * 1024 - line.utf8.count)
  }

  private func diapers(_ count: Int) -> [String] {
    (0..<count).map { _ in LogSampleLines.diaper() }
  }

  private func lines(_ upload: SealedUpload, _ key: LogKey = LogKeySample.key) throws -> [String] {
    let bytes = try LogBox.open(upload.box, as: .upload(id: upload.id), with: key)
    return try #require(String(bytes: bytes, encoding: .utf8)).components(separatedBy: "\n")
  }

  private func pack(_ entries: [[String]], unopened: Set<UUID> = []) throws -> PackedUploads {
    try PackedUploads(
      entries, with: CheckedLogKey(starting: LogKeySample.key), unopened: unopened)
  }

  // MARK: Sending

  @Test func packsUpTo100Lines() throws {
    let entries = diapers(150).map { [$0] }
    let packed = try pack(entries)
    #expect(packed.uploads.map(\.entries) == [Array(entries[..<100]), Array(entries[100...])])
    #expect(try packed.uploads.flatMap { try lines($0) } == entries.flatMap(\.self))
    #expect(packed.handedBack.isEmpty)
  }

  @Test func neverSplitsAnEntry() throws {
    let (first, whole, last) = (diapers(60), diapers(41), diapers(3))
    #expect(try pack([first, whole, last]).uploads.map(\.entries) == [[first], [whole, last]])
    let long = diapers(250)
    let packed = try pack([first, long, [], last])
    #expect(packed.uploads.map(\.entries) == [[first], [long], [last]])
  }

  @Test func packsBySizeToo() throws {
    let entries = (0..<17).map { _ in [largeLine()] }
    #expect(ArrivingLine(checking: entries[0][0]) == .birthDetails)
    let packed = try pack(entries)
    #expect(packed.uploads.map(\.entries.count) == [15, 2])
    #expect(try packed.uploads.flatMap { try lines($0) } == entries.flatMap(\.self))
    #expect(packed.handedBack.isEmpty)
  }

  /// 512 KiB less four bytes for the length, to the byte.
  @Test func theLargestBoxIsUsedUp() throws {
    let limit = 512 * 1024 - 4
    var entry = (0..<15).map { _ in largeLine() }
    let rest = limit - entry.reduce(0) { $0 + $1.utf8.count + 1 }
    let short = largeLine().trimmingCharacters(in: .whitespaces)
    entry.append(short + String(repeating: " ", count: rest - short.utf8.count))
    let fits = try pack([entry])
    #expect(fits.uploads.map(\.box.count) == [512 * 1024 + 29])
    entry[15] += " "
    let packed = try pack([diapers(1), entry, diapers(1)])
    #expect(packed.handedBack == [.init(entry: entry, reason: .tooLarge)])
    #expect(packed.uploads.count == 1)
  }

  @Test func aBadLineHandsItsWholeEntryBack() throws {
    let (good, other) = (diapers(2), diapers(1))
    let bad = [
      LogSampleLines.diaper(), LogSampleLines.note(String(repeating: "a", count: 5000)),
    ]
    let packed = try pack([good, bad, other])
    #expect(packed.uploads.map(\.entries) == [[good, other]])
    #expect(packed.handedBack == [.init(entry: bad, reason: .refusedLine)])
  }

  @Test func theNextIDOnlyAfterARowThatDidntOpen() throws {
    let entries = [diapers(2)]
    let first = try pack(entries)
    let again = try pack(entries)
    #expect(first.uploads.map(\.id) == again.uploads.map(\.id))
    #expect(first.uploads != again.uploads)

    let content = LogBox.content(of: entries[0])
    let ids = (0...3).map { LogKeySample.key.uploadID(of: content, attempt: $0) }
    for used in 0...3 {
      let packed = try pack(entries, unopened: Set(ids[..<used] + [UUID()]))
      #expect(packed.uploads.map(\.id) == [ids[used]])
      #expect(try packed.uploads.map { try lines($0) } == entries)
    }
    let packed = try pack(entries, unopened: Set(ids))
    #expect(packed.uploads.isEmpty)
    #expect(packed.handedBack == [.init(entry: entries[0], reason: .gaveUp)])
  }

  @Test func theSameUploadIsStoredOnce() async throws {
    let (phone, key) = try await started()
    let upload = try #require(try PackedUploads([diapers(1)], with: key).uploads.first)
    let first = try await phone.requests.add(upload, seen: nil, widget: nil, with: key)
    let second = try await phone.requests.add(upload, seen: nil, widget: nil, with: key)
    #expect([first.upload, second.upload] == [.stored, .there])
    let reading = try await phone.requests.uploads(after: nil, with: key)
    #expect(reading.uploads.map(\.position.id) == [upload.id])
    let position = try #require(reading.uploads.first?.position)
    #expect(reading.uploads == [ArrivedUpload(position: position, lines: upload.entries[0])])
  }

  // MARK: Reading

  private func started() async throws -> (LogTestPhone, CheckedLogKey) {
    let phone = LogTestPhone(server)
    return (phone, try await phone.membership.start(name: "Robin", nonce: phone.nonce).key)
  }

  /// Stores uploads of one line each. Those listed say a newer version sealed them.
  private func store(
    _ count: Int, newer: Set<Int> = [], with key: CheckedLogKey
  ) throws -> [UUID] {
    try (0..<count).map { number in
      let id = UUID()
      var box = try LogBox.seal(
        LogBox.content(of: diapers(1)), as: .upload(id: id), with: key.key)
      if newer.contains(number) { box[0] = 2 }
      return server.store(box, id: id, in: key.logID)
    }
  }

  private func reads() -> [String] {
    server.requests.filter { $0.url?.lastPathComponent == "uploads" }
      .compactMap { $0.url?.query() }
  }

  private func failure(_ phone: LogTestPhone, _ key: CheckedLogKey) async -> LogRequestFailure? {
    do {
      _ = try await phone.requests.uploads(after: nil, with: key)
      return nil
    } catch { return error as? LogRequestFailure }
  }

  @Test func goodBadGood() async throws {
    let (phone, key) = try await started()
    let good = [LogSampleLines.diaper(), LogSampleLines.note("Slept well")]
    let mixed = [good[0], #"{"v":2}"#, good[1], ""]
    var ids: [UUID] = []
    for lines in [good, mixed] {
      let id = UUID()
      let box = try LogBox.seal(LogBox.content(of: lines), as: .upload(id: id), with: key.key)
      ids.append(server.store(box, id: id, in: key.logID))
      if ids.count == 1 {
        // A box from another row, one cut short and one that isn't UTF-8.
        ids += [box, box.dropLast()].map { server.store($0, in: key.logID) }
        let id = UUID()
        let bytes = Data(good[0].utf8) + [0x0A, 0xFF]
        ids.append(
          server.store(
            try LogBox.seal(bytes, as: .upload(id: id), with: key.key), id: id, in: key.logID))
      }
    }
    let reading = try await phone.requests.uploads(after: nil, with: key)
    #expect(!reading.needsUpdate)
    #expect(reading.uploads.map(\.position.id) == ids)
    let positions = reading.uploads.map(\.position)
    try #require(positions.count == 5)
    #expect(
      reading.uploads == [
        ArrivedUpload(position: positions[0], lines: good), ArrivedUpload(unreadableAt: positions[1]),
        ArrivedUpload(unreadableAt: positions[2]), ArrivedUpload(position: positions[3], lines: [good[0], nil]),
        ArrivedUpload(position: positions[4], lines: good + [nil, nil]),
      ])
  }

  @Test func readsPagesOf50UpToTheNewestRow() async throws {
    let (phone, key) = try await started()
    #expect(try await phone.requests.uploads(after: nil, with: key) == ArrivedUploads())
    let ids = try store(120, with: key)
    let sent = reads().count
    let reading = try await phone.requests.uploads(after: nil, with: key)
    #expect(reading.uploads.map(\.position.id) == ids)
    let queries = reads().dropFirst(sent)
    #expect(queries.count == 4)
    #expect(queries.first?.contains("box") == false)
    #expect(queries.dropFirst().allSatisfy { $0.contains("limit=50") })

    let rest = try await phone.requests.uploads(after: reading.uploads[99].position, with: key)
    #expect(rest.uploads == Array(reading.uploads[100...]))
    let last = try #require(reading.uploads.last)
    #expect(try await phone.requests.uploads(after: last.position, with: key) == ArrivedUploads())
    #expect(reads().count == sent + 4 + 2 + 1)
  }

  /// The third row, the last of a page and the first of the next one.
  @Test(arguments: [(2, 1), (49, 1), (50, 2), (0, 1)])
  func stopsBeforeANewerVersion(row: Int, pages: Int) async throws {
    let (phone, key) = try await started()
    let ids = try store(110, newer: [row], with: key)
    let reading = try await phone.requests.uploads(after: nil, with: key)
    #expect(reading.needsUpdate)
    #expect(reading.uploads.map(\.position.id) == Array(ids[..<row]))
    #expect(reads().count == 1 + pages)
  }

  @Test func afterAGoodPageAFailureReturnsNothing() async throws {
    let (phone, key) = try await started()
    _ = try store(60, with: key)
    func second(_ fault: PretendLogServer.Fault) async -> LogRequestFailure? {
      server.fail(server.requests.count + 3, fault)
      return await failure(phone, key)
    }
    #expect(await second(.offline) == .offline)
    #expect(await second(.status(503)) == .unavailable)
    #expect(await second(.change { _ in [] }) == .invalidAnswer)
    #expect(
      await second(.change { .array(($0.arrayValue ?? []).reversed()) }) == .invalidAnswer)
    #expect(
      await second(
        .change { page in
          let rows = page.arrayValue ?? []
          return .array([rows[0]] + rows)
        }) == .invalidAnswer)
    #expect(
      await second(
        .change { page in
          var rows = page.arrayValue ?? []
          rows[3] = rows[3].with("log_id", .string(UUID().uuidString))
          return .array(rows)
        }) == .otherLog)
    #expect(
      await second(
        .change { page in
          var rows = page.arrayValue ?? []
          rows[3] = rows[3].with("box", .null)
          return .array(rows)
        }) == .invalidAnswer)
    #expect(await failure(phone, key) == nil)
  }

  @Test func rowsThatWereThereAndAreGoneMeanTheLogIsGone() async throws {
    let (phone, key) = try await started()
    _ = try store(1, with: key)
    let reading = try await phone.requests.uploads(after: nil, with: key)
    let position = try #require(reading.uploads.last?.position)
    server.remove(phone.account, from: key.logID)
    await #expect(throws: LogRequestFailure.notInLog) {
      try await phone.requests.uploads(after: position, with: key)
    }
  }
}

extension AnyJSON {
  func with(_ field: String, _ value: AnyJSON) -> AnyJSON {
    var fields = objectValue ?? [:]
    fields[field] = value
    return .object(fields)
  }
}
