#if DEBUG
  import CryptoKit
  import Foundation
  import Supabase
  import Testing

  @testable import Core

  /// What phones sent, and all it may say.
  struct LogRequests {
    let requests: [URLRequest]
    let key: LogKey
    var device: UUID?
    /// IDs the server knows already or may know.
    let ids: Set<String>
    let codes: Set<String>
    /// Push addresses, and the hash of the widget's own key.
    var tokens: Set<String> = []

    /// ADR 0028, "What the server holds": all a request may say outside its boxes.
    static let readable: [String: Set<String>] = [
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

    /// The same table: what an iPhone says about its pushes and its widget.
    static let pushes: [String: Set<String>] = [
      "register_push_device": ["p_device", "p_log", "p_token", "p_caregiver"],
      "register_widget_key": ["device_id", "key_hash"],
      "devices": ["id", "user_id", "log_id", "select", "widget_token"],
    ]

    /// Who is in a log and on which phones. Readable as before.
    static let members: [String: Set<String>] = [
      "create_invite": ["log_id", "practice"],
      "return_to_log": ["log_id", "device_nonce", "practice"],
      "members_on_several_devices": ["log_id", "practice"],
    ]

    static let headers: Set<String> = [
      "apikey", "authorization", "x-client-info", "accept", "content-type", "x-device-id",
      "x-widget-key", "prefer",
    ]

    /// What someone typed or could read out of an entry. None could turn up in hex by chance.
    static let secrets = [
      "Robin", "Sage", "Slept badly", "2026-08-06", "female", "birthDetails", "bottle", "diaper",
      "dirty", "nursing", "pump", "growth", "note", "correction", "breastMilk", "hlc", "marks",
      "4321.5", "43.21",
    ]

    func check() throws {
      for request in requests {
        let name = try #require(request.url).lastPathComponent
        let known = Self.readable[name] ?? Self.pushes[name] ?? Self.members[name]
        let readable = try #require(known, "\(name)")
        for (field, value) in try fields(request) {
          #expect(readable.contains(field), "\(name) \(field)")
          #expect(isExpected(value, field), "\(name) \(field)")
        }
        checkHeaders(request)
      }
    }

    /// Query and body together. A field without a value isn't sent.
    func fields(_ request: URLRequest) throws -> [(String, String)] {
      let url = try #require(request.url)
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let body = try request.httpBody.map {
        try JSONDecoder().decode([String: AnyJSON].self, from: $0)
      }
      return query.map { ($0.name, $0.value ?? "") }
        + (body ?? [:]).filter { $0.value != .null }.map {
          ($0.key, $0.value.stringValue ?? ($0.value == .bool(false) ? "false" : "?"))
        }
    }

    func isExpected(_ value: String, _ field: String) -> Bool {
      switch field {
      case "log_id", "id", "owner_id", "device_nonce", "seen", "through", "p_device", "p_log",
        "p_caregiver", "device_id", "user_id":
        let id = value.lowercased()
        return ids.contains(id.hasPrefix("eq.") ? String(id.dropFirst(3)) : id)
      case "code": return codes.contains(value)
      case "p_token", "widget_token", "key_hash": return tokens.contains(value)
      case "key_check": return value == "\\x" + key.check.hex
      case "name_box": return isBox(value, [256])
      case "widget_box": return isBox(value, [8 * 1024])
      case "box": return isBox(value, [2 * 1024, 8 * 1024])
      case "created_at": return value.wholeMatch(of: /(gt|lte)\.[-0-9T:.]+Z/) != nil
      default:
        return [
          "log_id,id,created_at", "log_id,id,box,created_at", "id", "eq.false", "false", "1", "50", "2",
          "created_at.asc.nullslast", "created_at.desc.nullslast",
        ].contains(value)
      }
    }

    func isBox(_ text: String, _ sizes: [Int]) -> Bool {
      text.hasPrefix("\\x01") && sizes.contains((text.count - 2) / 2 - 29)
    }

    func checkHeaders(_ request: URLRequest) {
      for (name, value) in request.allHTTPHeaderFields ?? [:] {
        #expect(Self.headers.contains(name.lowercased()), "\(name)")
        switch name.lowercased() {
        case "x-device-id": #expect(value == device?.uuidString)
        case "apikey": #expect(value == "sb_publishable_synthetic")
        case "authorization":
          #expect(value.hasPrefix("Bearer ") && ids.contains(String(value.dropFirst(7))))
        default: break
        }
      }
    }

    // MARK: Searches

    static func bytes(_ request: URLRequest) -> Data {
      let address = request.url?.absoluteString ?? ""
      let headers = (request.allHTTPHeaderFields ?? [:]).map { "\($0): \($1)\n" }.joined()
      return Data("\(address)\n\(headers)".utf8) + (request.httpBody ?? Data())
    }

    /// As bytes, hex and both kinds of Base64.
    static func encodings(_ value: Data) -> [Data] {
      let base64 = value.base64EncodedString().replacing("=", with: "")
      let url = base64.replacing("+", with: "-").replacing("/", with: "_")
      return [value] + [value.hex, value.hex.uppercased(), base64, url].map { Data($0.utf8) }
    }

    /// Every key, and what someone typed or could read out of an entry.
    var needles: [Data] {
      let values =
        [key.bytes]
        + [key.logValue, key.widgetValue].map { $0.withUnsafeBytes { Data($0) } }
      let salt = withUnsafeBytes(of: key.logID.uuid) { Data($0) }
      let idValue = HKDF<CryptoKit.SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: key.bytes), salt: salt,
        info: Data("changelog/1/id".utf8), outputByteCount: 32
      ).withUnsafeBytes { Data($0) }
      return (values + [idValue]).flatMap(Self.encodings)
        + Self.secrets.map { Data($0.utf8) }
        + ["Slept badly", "2026-08-06"].map { Data(Data($0.utf8).hex.utf8) }
    }
  }
#endif
