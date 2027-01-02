import Core
import Foundation

/// The app and the iPhone as reports name them.
struct ReportPhone: Equatable, Sendable {
  var release: String?
  var version: String?
  var build: String?
  var system: String?
  var systemBuild: String?
  var model: String?

  static let here: ReportPhone = {
    let info = Bundle.main.infoDictionary ?? [:]
    let text = { (key: String) in info[key] as? String ?? "" }
    let (version, build) = (text("CFBundleShortVersionString"), text("CFBundleVersion"))
    let system = ProcessInfo.processInfo.operatingSystemVersion
    let patch = system.patchVersion == 0 ? "" : ".\(system.patchVersion)"
    return ReportPhone(
      release: ReportFilter.text("\(text("CFBundleIdentifier"))@\(version)+\(build)", .release),
      version: ReportFilter.text(version, .version), build: ReportFilter.text(build, .digits),
      system: "\(system.majorVersion).\(system.minorVersion)\(patch)",
      systemBuild: ReportFilter.text(name("kern.osversion"), .word),
      model: ReportFilter.text(name("hw.machine"), .model) ?? "simulator")
  }()

  private static func name(_ key: String) -> String? {
    var size = 0
    guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
    return String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
  }
}

/// One thing the app timed, in Sentry's words. Written field by field from the list of names, so nothing else can be
/// in it. With it, what ran meanwhile.
struct ReportEnvelope {
  struct Image: Equatable, Sendable {
    let debugID: String
    let address: String
    let size: UInt64
    let file: String?
  }

  typealias Fields = [String: Any]

  let timing: ReportTiming
  let user: String
  var phone = ReportPhone.here
  let sdk: String
  let mainThread: UInt64
  /// Made for this one report.
  private let event = Self.hex(UUID())

  init(timing: ReportTiming, user: String, sdk: String, mainThread: UInt64) {
    (self.timing, self.user, self.sdk, self.mainThread) = (timing, user, sdk, mainThread)
  }

  /// - Parameter images: The binaries the profile's addresses are in.
  func data(_ profile: ReportProfile?, in images: [Image] = []) throws -> Data {
    var lines = [try Self.line(["event_id": event, "sdk": library])]
    func add(_ type: String, _ content: Fields) throws {
      let bytes = try Self.line(content)
      lines += [try Self.line(["type": type, "length": bytes.count]), bytes]
    }
    try add("transaction", transaction)
    if let profile, !images.isEmpty { try add("profile", fields(of: profile, images)) }
    return Data(lines.joined(separator: Data("\n".utf8)))
  }

  private static func line(_ fields: Fields) throws -> Data {
    try JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
  }

  static func hex(_ id: UUID) -> String {
    id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  private static func span() -> String {
    let text = String(UInt64.random(in: 1...UInt64.max), radix: 16)
    return String(repeating: "0", count: 16 - text.count) + text
  }

  private func time(_ seconds: Double) -> Double { timing.start.timeIntervalSince1970 + seconds }

  // MARK: The fields

  private var library: Fields {
    ["name": "sentry.cocoa", "version": sdk, "settings": ["infer_ip": "never"]]
  }

  /// What both parts say about the app and the iPhone.
  private var about: Fields {
    Self.known([
      "platform": "cocoa", "environment": ReportFilter.environment, "release": phone.release,
    ])
  }

  private static func known(_ fields: [String: Any?]) -> Fields { fields.compactMapValues(\.self) }

  private static func sizes(_ sizes: [ReportSize: Int]) -> Fields {
    Dictionary(uniqueKeysWithValues: sizes.map { ($0.key.rawValue, $0.key.rounded($0.value)) })
  }

  private var transaction: Fields {
    let (trace, root) = (Self.hex(timing.id), Self.span())
    let ids = timing.steps.map { _ in Self.span() }
    let words = Dictionary(
      uniqueKeysWithValues: timing.words.map { ($0.key.rawValue, $0.value.rawValue) })
    var sizes = timing.sizes
    if timing.trace != .scroll { sizes[.uncoveredMilliseconds] = timing.uncovered }
    let spans = zip(timing.steps, ids).map { step, id -> Fields in
      [
        "trace_id": trace, "span_id": id, "parent_span_id": step.parent.map { ids[$0] } ?? root,
        "op": step.isMain ? "main thread" : "background", "description": step.name.rawValue,
        "start_timestamp": time(step.start), "timestamp": time(step.end ?? step.start),
        "status": "ok", "origin": "manual", "data": Self.sizes(step.sizes),
      ]
    }
    let whole: Fields = [
      "trace_id": trace, "span_id": root, "op": "app", "status": "ok", "origin": "manual",
      "data": Self.sizes(sizes).merging(words) { $1 },
    ]
    let contexts: Fields = [
      "trace": whole,
      "app": Self.known(["app_version": phone.version, "app_build": phone.build]),
      "os": Self.known(["name": "iOS", "version": phone.system, "build": phone.systemBuild]),
      "device": Self.known(["model": phone.model, "family": "iPhone", "arch": "arm64"]),
    ]
    let own: [String: Any?] = [
      "event_id": event, "type": "transaction", "transaction": timing.trace.rawValue,
      "transaction_info": ["source": "custom"], "dist": phone.build,
      "start_timestamp": time(0), "timestamp": time(timing.seconds),
      // Without an empty place, Sentry writes the city on every step.
      "user": ["id": user, "geo": Fields()] as Fields,
      "sdk": library, "contexts": contexts, "tags": words, "spans": spans,
    ]
    return about.merging(Self.known(own)) { $1 }
  }

  private func fields(of profile: ReportProfile, _ images: [Image]) -> Fields {
    let binaries = images.map {
      Self.known([
        "type": "macho", "debug_id": $0.debugID, "image_addr": $0.address, "image_size": $0.size,
        "code_file": $0.file,
      ])
    }
    let time = timing.start.ISO8601Format(
      .iso8601(timeZone: .gmt, includingFractionalSeconds: true))
    let own: Fields = [
      "event_id": Self.hex(UUID()), "version": "1", "timestamp": time,
      "os": Self.known([
        "name": "iOS", "version": phone.system, "build_number": phone.systemBuild,
      ]),
      "device": Self.known([
        "model": phone.model, "architecture": "arm64", "manufacturer": "Apple",
        // Sentry wants a language. Always this one: undetermined.
        "is_emulator": false, "locale": "und",
      ]),
      "transaction": [
        "id": event, "name": timing.trace.rawValue, "trace_id": Self.hex(timing.id),
        "active_thread_id": mainThread,
      ],
      "debug_meta": ["images": binaries], "profile": profile.fields,
    ]
    return about.merging(own) { $1 }
  }
}
