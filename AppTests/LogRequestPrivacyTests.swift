#if DEBUG
  import CryptoKit
  import Foundation
  import Supabase
  import Testing

  @testable import Core

  /// Everything the new code sends, looked at as a whole: address, query, headers and body.
  struct LogRequestPrivacyTests {
    private let server = PretendLogServer()
    private let now = Date(timeIntervalSince1970: 1_798_800_000)
    private let device = UUID()

    /// ADR 0028, "What the server holds": all a request may say outside its boxes.
    private static let readable: [String: Set<String>] = [
      "start_log": ["log_id", "key_check", "name_box", "device_nonce"],
      "look_at_invite": ["code"],
      "join_log": ["code", "name_box", "device_nonce"],
      "my_logs": [],
      "my_log_by_nonce": ["device_nonce"],
      "log_status": ["log_id"],
      "log_people": ["log_id"],
      "add_upload": ["log_id", "id", "box", "seen", "widget_box"],
      "put_widget_box": ["log_id", "through", "box"],
      "uploads": ["log_id", "select", "order", "limit", "created_at"],
      "logs": ["id", "owner_id", "practice", "select"],
      "widget-summary": ["v"],
    ]

    private static let headers: Set<String> = [
      "apikey", "authorization", "x-client-info", "accept", "content-type", "x-device-id",
      "x-widget-key", "prefer",
    ]

    /// What someone typed or could read out of an entry. None could turn up in hex by chance.
    private static let secrets = [
      "Robin", "Sage", "Slept badly", "2026-08-06", "female", "birthDetails", "bottle", "diaper",
      "dirty", "nursing", "pump", "growth", "note", "correction", "breastMilk", "hlc", "marks",
      "4321.5", "43.21",
    ]

    private struct Everything {
      let requests: [URLRequest]
      let key: LogKey
      /// IDs the server knows already or may know.
      let ids: Set<String>
      let codes: Set<String>
    }

    private func line(_ event: CareEvent) throws -> String {
      try #require(String(bytes: Journal.line(for: event), encoding: .utf8))
    }

    private func event(_ minutes: Double, _ kind: CareEvent.Kind) -> CareEvent {
      CareEvent(date: now + minutes * 60, kind: kind)
    }

    private var nursing: [CareEvent] {
      let start = event(-50, .nursingStart(side: .left))
      return [
        start, event(-45, .nursingSwitch(startID: start.id, side: .right)),
        event(-40, .nursingStop(startID: start.id)),
      ]
    }

    /// Each kind of entry, a note, an edit and a deletion.
    private var entries: [[CareEvent]] {
      let bottle = event(
        -90, .bottle(amount: Volume(value: 43.21, unit: .milliliters), milk: .breastMilk))
      let pump = event(-80, .pumpStart)
      let stop = event(-70, .pumpStop(startID: pump.id))
      let diaper = event(-60, .diaper(.dirty))
      let growth = GrowthMeasurement(weight: Weight(value: 4321.5, unit: .grams))
      return [
        [
          bottle,
          event(-30, .correction(entryID: bottle.id, replacement: .diaper(date: now, kind: .wet))),
        ],
        [
          pump, stop,
          event(-69, .pumpAmount(stopID: stop.id, amount: Volume(value: 80, unit: .milliliters))),
        ],
        [diaper, event(-20, .correction(entryID: diaper.id, replacement: nil))],
        [event(-65, .pump(amount: Volume(value: 80, unit: .milliliters), duration: 600))],
        [event(-10, .growth(growth))], [event(-5, .note("Slept badly"))], nursing,
        [stop, event(-68, .stopUndone(stopID: stop.id))],
      ]
    }

    private func birthDetails() throws -> String {
      let stamp = CareEvent.HLC(wall: 1_798_800_000_000, counter: 0)
      return try BirthDetailsLine.text(
        for: WaitingBirthDetails(
          birthDate: .init(change: .init(value: BirthDate(text: "2026-08-06"), stamp: stamp)),
          sex: .init(change: .init(value: .female, stamp: stamp))))
    }

    /// Uses every request there is.
    private func everything() async throws -> Everything {
      let owner = LogTestPhone(server, device: device)
      let guest = LogTestPhone(server, device: device)
      let started = try await owner.membership.start(name: "Robin", nonce: owner.nonce)
      let (key, logID) = (started.key, started.log.logID)
      let code = LogKeyCode(key: key.key, invite: server.invite(to: logID))
      _ = try await guest.membership.join(code, name: "Sage", nonce: guest.nonce)
      _ = try await guest.membership.takeKey(from: code)

      let lines = try entries.map { try $0.map(line) } + [[try birthDetails()]]
      let content = try #require(
        WidgetContent(events: entries.flatMap(\.self), now: now, calendar: .current))
      var seen: UUID?
      var uploads: [UUID] = []
      for entry in lines {
        let packed = try PackedUploads([entry], with: key)
        #expect(packed.handedBack.isEmpty)
        let upload = try #require(packed.uploads.first)
        let answer = try await owner.requests.add(upload, seen: seen, widget: content, with: key)
        #expect(answer.widgetBox == .taken)
        seen = upload.id
        uploads.append(upload.id)
      }
      let last = try #require(seen)
      _ = try await owner.requests.putWidgetBox(content, through: last, with: key)
      let reading = try await guest.requests.uploads(after: nil, with: key)
      #expect(
        reading.uploads
          == zip(reading.uploads, lines).map { ArrivedUpload(position: $0.position, lines: $1) })
      _ = try await guest.requests.uploads(after: reading.uploads[0].position, with: key)
      _ = try await guest.requests.people(in: logID)
      try await askForTheWidget(key: key.key, user: guest.account)
      #expect(try await owner.membership.end(logID) {} == .ended)
      let ids = [logID, owner.account, guest.account, owner.nonce, guest.nonce] + uploads
      return Everything(
        requests: server.requests, key: key.key,
        ids: Set(ids.map { $0.uuidString.lowercased() }),
        codes: [try #require(code.invite).serverCode])
    }

    private func askForTheWidget(key: LogKey, user: UUID) async throws {
      var access = LogSampleAccess.make(log: key.logID)
      access.widgetValue = key.widgetValue.withUnsafeBytes { Data($0) }
      server.change { $0.widgetKeys[LogSampleAccess.key] = (user, key.logID) }
      let server = server
      let answer = try await WidgetLogRequest.fetch(access) { try await server.fetch($0) }
      #expect(answer.content != nil)
    }

    @Test func requestsSayOnlyWhatTheServerMayRead() async throws {
      let all = try await everything()
      let asked = Set(all.requests.compactMap { $0.url?.lastPathComponent })
      #expect(asked == Set(Self.readable.keys))
      for request in all.requests {
        let url = try #require(request.url)
        let name = url.lastPathComponent
        for (field, value) in try fields(request) {
          #expect(Self.readable[name]?.contains(field) == true, "\(name) \(field)")
          #expect(isExpected(value, field, all), "\(name) \(field)")
        }
        checkHeaders(request, all)
      }
    }

    /// Query and body together. A field without a value isn't sent.
    private func fields(_ request: URLRequest) throws -> [(String, String)] {
      let url = try #require(request.url)
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let body = try request.httpBody.map {
        try JSONDecoder().decode([String: AnyJSON].self, from: $0)
      }
      return query.map { ($0.name, $0.value ?? "") }
        + (body ?? [:]).filter { $0.value != .null }.map { ($0.key, $0.value.stringValue ?? "?") }
    }

    private func isExpected(_ value: String, _ field: String, _ all: Everything) -> Bool {
      switch field {
      case "log_id", "id", "owner_id", "device_nonce", "seen", "through":
        let id = value.lowercased()
        return all.ids.contains(id.hasPrefix("eq.") ? String(id.dropFirst(3)) : id)
      case "code": return all.codes.contains(value)
      case "key_check": return value == "\\x" + all.key.check.hex
      case "name_box": return isBox(value, [256])
      case "widget_box": return isBox(value, [8 * 1024])
      case "box": return isBox(value, [2 * 1024, 8 * 1024])
      case "created_at": return value.wholeMatch(of: /(gt|lte)\.[-0-9T:.]+Z/) != nil
      default:
        return [
          "log_id,id,created_at", "log_id,id,box,created_at", "id", "eq.false", "1", "50", "2",
          "created_at.asc.nullslast", "created_at.desc.nullslast",
        ].contains(value)
      }
    }

    private func isBox(_ text: String, _ sizes: [Int]) -> Bool {
      text.hasPrefix("\\x01") && sizes.contains((text.count - 2) / 2 - 29)
    }

    private func checkHeaders(_ request: URLRequest, _ all: Everything) {
      for (name, value) in request.allHTTPHeaderFields ?? [:] {
        #expect(Self.headers.contains(name.lowercased()), "\(name)")
        switch name.lowercased() {
        case "x-device-id": #expect(value == device.uuidString)
        case "apikey": #expect(value == "sb_publishable_synthetic")
        case "authorization":
          #expect(value.hasPrefix("Bearer ") && all.ids.contains(String(value.dropFirst(7))))
        default: break
        }
      }
    }

    // MARK: Searches

    private func bytes(_ request: URLRequest) -> Data {
      let address = request.url?.absoluteString ?? ""
      let headers = (request.allHTTPHeaderFields ?? [:]).map { "\($0): \($1)\n" }.joined()
      return Data("\(address)\n\(headers)".utf8) + (request.httpBody ?? Data())
    }

    /// As bytes, hex and both kinds of Base64.
    private func encodings(_ value: Data) -> [Data] {
      let base64 = value.base64EncodedString().replacing("=", with: "")
      let url = base64.replacing("+", with: "-").replacing("/", with: "_")
      return [value] + [value.hex, value.hex.uppercased(), base64, url].map { Data($0.utf8) }
    }

    @Test func noRequestHoldsAKeyOrAnythingTyped() async throws {
      let all = try await everything()
      let values =
        [all.key.bytes]
        + [all.key.logValue, all.key.widgetValue].map { $0.withUnsafeBytes { Data($0) } }
      let salt = withUnsafeBytes(of: all.key.logID.uuid) { Data($0) }
      let idValue = HKDF<CryptoKit.SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: all.key.bytes), salt: salt,
        info: Data("changelog/1/id".utf8), outputByteCount: 32
      ).withUnsafeBytes { Data($0) }
      let needles =
        (values + [idValue]).flatMap(encodings)
        + Self.secrets.map { Data($0.utf8) }
        + ["Slept badly", "2026-08-06"].map { Data(Data($0.utf8).hex.utf8) }
      for request in all.requests {
        let sent = bytes(request)
        let name = request.url?.lastPathComponent ?? ""
        #expect(!needles.contains { sent.range(of: $0) != nil }, "\(name)")
        // The check value goes out once, when the log starts.
        let holdsCheck = encodings(all.key.check).contains { sent.range(of: $0) != nil }
        #expect(holdsCheck == (name == "start_log"), "\(name)")
      }
      // The search finds what it looks for.
      let check = Data("text \(all.key.bytes.hex) text".utf8)
      #expect(needles.contains { check.range(of: $0) != nil })
    }

    @Test func savesLookTheSameFromOutside() async throws {
      let phone = LogTestPhone(server, device: device)
      let started = try await phone.membership.start(name: "Robin", nonce: phone.nonce)
      let stamp = CareEvent.HLC(wall: 1_798_800_000_000, counter: 0)
      let birthDate = try BirthDetailsLine.text(
        for: WaitingBirthDetails(
          birthDate: .init(change: .init(value: BirthDate(text: "2026-08-06"), stamp: stamp))))
      let saves = [
        [try line(event(-30, .diaper(.wet)))],
        [try line(event(-20, .bottle(amount: Volume(value: 120, unit: .milliliters))))],
        try nursing.map(line), [birthDate],
      ]
      #expect(Set(saves.map { $0.joined().utf8.count }).count == saves.count)
      let content = try #require(WidgetContent(events: nursing, now: now, calendar: .current))
      let sent = server.requests.count
      for save in saves {
        let upload = try #require(
          try PackedUploads([save], with: started.key).uploads.first)
        // Any ID: the length is what counts.
        _ = try await phone.requests.add(
          upload, seen: UUID(), widget: content, with: started.key)
      }
      let requests = server.requests.dropFirst(sent)
      #expect(requests.count == saves.count)
      #expect(Set(requests.map { bytes($0).count }).count == 1)
    }
  }
#endif
