#if DEBUG
  import Foundation
  import Supabase

  /// The functions of `encrypted_logs.sql`, with their checks in the same order.
  extension PretendLogServer.State {
    typealias Refusal = PretendLogServer.Refusal
    private typealias Log = PretendLogServer.Log

    /// - Returns: No JSON where the server sends no body.
    mutating func answer(_ request: URLRequest) throws -> (Int, AnyJSON?) {
      guard let url = request.url else { return (404, nil) }
      let query = Dictionary(
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
          ($0.name, [$0.value ?? ""])
        }, uniquingKeysWith: +)
      if url.lastPathComponent == "widget-summary" { return widget(request, query) }
      let token = request.value(forHTTPHeaderField: "Authorization")?.dropping("Bearer ")
      guard let caller = token.flatMap(UUID.init(uuidString:)) else { return (401, nil) }
      switch (request.httpMethod, url.lastPathComponent) {
      case ("GET", "uploads"): return (200, uploads(query, caller))
      case ("DELETE", "logs"): return (200, delete(query, caller))
      case ("DELETE", "members"): return (200, deleteMember(query, caller))
      case ("POST", let function):
        let values = try request.httpBody.map {
          try JSONDecoder().decode([String: AnyJSON].self, from: $0)
        }
        return try call(function, Values(json: values ?? [:]), caller).map { (200, $0) }
          ?? (404, nil)
      default: return (404, nil)
      }
    }

    struct Values {
      let json: [String: AnyJSON]

      func text(_ name: String) -> String? { json[name]?.stringValue }
      func id(_ name: String) -> UUID? { text(name).flatMap(UUID.init(uuidString:)) }
      /// Postgres takes text without the prefix as its characters.
      func bytes(_ name: String) -> Data? {
        text(name).map { LogBytes.read($0) ?? Data($0.utf8) }
      }

      func box(_ name: String, _ purpose: LogBox.Purpose) throws(Refusal) -> Data {
        guard let box = bytes(name), box.first == 1,
          purpose.sizes.contains(box.count - 29)
        else { throw .box }
        return box
      }
    }

    private mutating func call(
      _ function: String, _ values: Values, _ caller: UUID
    ) throws -> AnyJSON? {
      let forMembers = ["log_people", "add_upload", "put_widget_box"]
      if !forMembers.contains(function), withoutApple.contains(caller) { throw Refusal.noApple }
      switch function {
      case "start_log": return try start(values, caller)
      case "look_at_invite":
        let log = try log(ofInvite: values.text("code"))
        let own = log.members.first { $0.user == caller }
        return [
          "log_id": log.id.answer, "key_check": log.check.answer,
          "name_box": own?.nameBox.answer ?? .null,
        ]
      case "join_log": return try join(values, caller)
      case "my_logs":
        let own = logs.values.sorted {
          ($1.started, $0.id.uuidString) < ($0.started, $1.id.uuidString)
        }
        return .array(own.compactMap { ownLog($0.id, caller) })
      case "my_log_by_nonce":
        let phone = phones.first { $0.user == caller && $0.nonce == values.id("device_nonce") }
        return phone.flatMap { ownLog($0.log, caller) } ?? .null
      case "log_status":
        let id = values.id("log_id")
        let log = id.flatMap { logs[$0] }
        let isIn = log?.members.contains { $0.user == caller } == true
        return [
          "log_id": id?.answer ?? .null,
          "status": isIn ? (log?.owner == caller ? "owner" : "active") : "removed",
        ]
      case "log_people":
        let log = try log(ofMember: caller, values)
        let people = log.members.map { member -> AnyJSON in
          [
            "user_id": member.user.answer, "caregiver_id": member.caregiver.answer,
            "role": member.user == log.owner ? "owner" : "member",
            "name_box": member.nameBox.answer,
          ]
        }
        return ["log_id": log.id.answer, "people": .array(people)]
      case "add_upload": return try add(values, caller)
      case "put_widget_box": return try putWidgetBox(values, caller)
      default: return try callMembers(function, values, caller)
      }
    }

    // MARK: Starting and joining

    private mutating func start(_ values: Values, _ caller: UUID) throws -> AnyJSON {
      guard let id = values.id("log_id"), let nonce = values.id("device_nonce") else {
        throw Refusal.missing
      }
      guard let check = values.bytes("key_check"), check.count == 32 else {
        throw Refusal.keyCheck
      }
      let name = try values.box("name_box", .name(account: caller))
      if let log = logs[id] {
        guard log.owner == caller, log.check == check,
          phones.contains(.init(log: id, user: caller, nonce: nonce))
        else { throw Refusal.used }
      } else {
        guard logs.values.count(where: { $0.owner == caller }) < 50 else { throw Refusal.limit }
        let owner = PretendLogServer.Member(
          user: caller, caregiver: caregiver(of: caller), nameBox: name)
        logs[id] = Log(id: id, check: check, started: now, members: [owner])
        try bind(.init(log: id, user: caller, nonce: nonce))
      }
      return ownLog(id, caller) ?? .null
    }

    private mutating func join(_ values: Values, _ caller: UUID) throws -> AnyJSON {
      guard let nonce = values.id("device_nonce") else { throw Refusal.missing }
      let name = try values.box("name_box", .name(account: caller))
      let code = values.text("code") ?? ""
      let log = try log(ofInvite: code)
      let cameBefore = invites.values.contains { $0.log == log.id && $0.consumedBy == caller }
      invites[code]?.consumedBy = caller
      if !log.members.contains(where: { $0.user == caller }) {
        if cameBefore { caregivers[caller] = nil }
        let new = PretendLogServer.Member(
          user: caller, caregiver: caregiver(of: caller), nameBox: name)
        logs[log.id]?.members.append(new)
      }
      try bind(.init(log: log.id, user: caller, nonce: nonce))
      return ownLog(log.id, caller) ?? .null
    }

    private mutating func caregiver(of account: UUID) -> UUID {
      if let known = caregivers[account] { return known }
      let new = caregiverIDs.isEmpty ? UUID() : caregiverIDs.removeFirst()
      caregivers[account] = new
      return new
    }

    mutating func bind(_ phone: PretendLogServer.Phone) throws(Refusal) {
      if let known = phones.first(where: { $0.user == phone.user && $0.nonce == phone.nonce }) {
        guard known.log == phone.log else { throw .used }
        return
      }
      guard phones.count(where: { $0.user == phone.user && $0.log == phone.log }) < 200 else {
        throw .limit
      }
      phones.insert(phone)
    }

    private func log(ofInvite code: String?) throws(Refusal) -> PretendLogServer.Log {
      guard let invite = code.flatMap({ invites[$0] }), invite.consumedBy == nil,
        invite.expires > now, let log = logs[invite.log]
      else { throw .invite }
      return log
    }

    private func ownLog(_ id: UUID, _ account: UUID) -> AnyJSON? {
      guard let log = logs[id], let own = log.members.first(where: { $0.user == account })
      else { return nil }
      let others = log.members.filter { $0.user != account }.map { member -> AnyJSON in
        ["user_id": member.user.answer, "name_box": member.nameBox.answer]
      }
      return [
        "log_id": id.answer, "key_check": log.check.answer, "caregiver_id": own.caregiver.answer,
        "started_at_ms": .integer(Int(log.started / 1000)), "others": .array(others),
      ]
    }

    // MARK: Uploads

    func log(ofMember caller: UUID, _ values: Values) throws(Refusal) -> PretendLogServer.Log {
      guard let log = values.id("log_id").flatMap({ logs[$0] }),
        log.members.contains(where: { $0.user == caller })
      else { throw .notActive }
      return log
    }

    private mutating func add(_ values: Values, _ caller: UUID) throws -> AnyJSON {
      let log = try log(ofMember: caller, values)
      guard let id = values.id("id") else { throw Refusal.missing }
      func answer(_ upload: AnyJSON, taken: Bool) -> AnyJSON {
        [
          "log_id": log.id.answer, "id": id.answer, "upload": upload,
          "widget_box": taken ? "taken" : "not_taken",
        ]
      }
      if log.uploads.contains(where: { $0.id == id }) { return answer("there", taken: false) }
      let box = try values.box("box", .upload(id: id))
      let widget =
        try values.bytes("widget_box") == nil
        ? nil : values.box("widget_box", .widget(through: id))
      guard !full.contains(caller) else { throw Refusal.limit }
      let newest = log.uploads.last
      let time = max(now, (newest?.time ?? .min) + 1)
      logs[log.id]?.uploads.append(.init(id: id, box: box, time: time))
      guard let widget, values.id("seen") == newest?.id else {
        return answer("stored", taken: false)
      }
      logs[log.id]?.widgetBox = (id, widget)
      return answer("stored", taken: true)
    }

    private mutating func putWidgetBox(_ values: Values, _ caller: UUID) throws -> AnyJSON {
      let log = try log(ofMember: caller, values)
      let through = values.id("through")
      let box = try values.box("box", .widget(through: log.id))
      func answer(_ text: AnyJSON) -> AnyJSON { ["log_id": log.id.answer, "widget_box": text] }
      guard let newest = log.uploads.last?.id, newest == through else { return answer("behind") }
      if log.widgetBox?.through == newest { return answer("covered") }
      if log.widgetBox == nil, full.contains(caller) { throw Refusal.limit }
      logs[log.id]?.widgetBox = (newest, box)
      return answer("taken")
    }

    private func uploads(_ query: [String: [String]], _ caller: UUID) -> AnyJSON {
      let id = query["log_id"]?.first?.dropping("eq.").flatMap(UUID.init(uuidString:))
      guard let log = id.flatMap({ logs[$0] }), log.members.contains(where: { $0.user == caller })
      else { return [] }
      let fields = query["select"]?.first?.split(separator: ",").map(String.init) ?? []
      var rows = log.uploads
      for bound in query["created_at"] ?? [] {
        if let time = bound.dropping("gt.").flatMap(Self.microseconds) {
          rows.removeAll { $0.time <= time }
        } else if let time = bound.dropping("lte.").flatMap(Self.microseconds) {
          rows.removeAll { $0.time > time }
        }
      }
      if query["order"]?.first?.hasPrefix("created_at.desc") == true { rows.reverse() }
      if let limit = query["limit"]?.first.flatMap({ Int($0) }) { rows = Array(rows.prefix(limit)) }
      return .array(
        rows.map { row in
          let all: [String: AnyJSON] = [
            "log_id": log.id.answer, "id": row.id.answer, "box": row.box.answer,
            "created_at": .string(Self.timestamp(row.time)),
          ]
          return .object(all.filter { fields.contains($0.key) })
        })
    }

    private mutating func delete(_ query: [String: [String]], _ caller: UUID) -> AnyJSON {
      guard let id = query["id"]?.first?.dropping("eq.").flatMap(UUID.init(uuidString:)),
        query["owner_id"]?.first?.dropping("eq.").flatMap(UUID.init(uuidString:)) == caller,
        query["practice"] == ["eq.false"], logs[id]?.owner == caller
      else { return [] }
      logs[id] = nil
      invites = invites.filter { $0.value.log != id }
      phones = phones.filter { $0.log != id }
      widgetKeys = widgetKeys.filter { $0.value.log != id }
      return [["id": id.answer]]
    }

    private func widget(
      _ request: URLRequest, _ query: [String: [String]]
    ) -> (Int, AnyJSON?) {
      guard query["v"] == ["2"], let text = request.value(forHTTPHeaderField: "x-widget-key"),
        let phone = Data(base64URL: text).flatMap({ widgetKeys[$0] }), let log = logs[phone.log],
        log.members.contains(where: { $0.user == phone.user })
      else { return (401, nil) }
      let newest = log.uploads.last
      let box = log.widgetBox.flatMap { $0.through == newest?.id ? $0.box : nil }
      return (
        200,
        [
          "upload_id": newest?.id.answer ?? .null,
          "uploaded_at_ms": newest.map { .integer(Int($0.time / 1000)) } ?? .null,
          "box": box?.answer ?? .null,
        ]
      )
    }

    // MARK: Times like Postgres

    static func timestamp(_ time: Int64) -> String {
      let whole = Date(timeIntervalSince1970: Double(time / 1_000_000)).ISO8601Format().dropLast()
      let digits = String(format: "%06lld", time % 1_000_000).replacing(/0+$/, with: "")
      return whole + (digits.isEmpty ? "" : ".\(digits)") + "+00:00"
    }

    /// Of the text a phone sends: six digits and `Z`.
    private static func microseconds(_ text: String) -> Int64? {
      guard let match = text.wholeMatch(of: /(.+)\.(\d{6})Z/), let rest = Int64(match.2),
        let date = try? Date("\(match.1)Z", strategy: .iso8601)
      else { return nil }
      return Int64(date.timeIntervalSince1970) * 1_000_000 + rest
    }
  }

  extension String {
    func dropping(_ prefix: String) -> String? {
      hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
  }

  extension UUID {
    var answer: AnyJSON { .string(uuidString.lowercased()) }
  }

  extension Data {
    fileprivate var answer: AnyJSON { .string(LogBytes.text(self)) }
  }
#endif
