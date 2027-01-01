import Foundation
@preconcurrency import SentryWithoutUIKit
import Testing

@testable import Core

/// The real Sentry, with a stub for its server. It is one per process, so these run one after the other.
@MainActor @Suite(.serialized)
struct ReportPrivacyTests {
  /// What must never leave, each in a place where Sentry, iOS or a mistake of ours could put it.
  enum Planted {
    static let name = "Testname"
    static let note = "woke up twice, 120 mL"
    static let id = "5E1F0000-AAAA-4BBB-8CCC-0123456789AB"
    static let key = "sb_publishable_planted"
    static let address = "https://planted.supabase.co/rest/v1/uploads?log=\(id)"
    static let path =
      "/var/mobile/Containers/Data/Application/\(id)/Library/CareJournal/events.jsonl"
    static let register = "0x656d614e74736554"
    static let all = [
      name, "woke up", "120 mL", id, id.lowercased(), key, "planted", "supabase.co", "CareJournal",
      register, "Europe/Berlin", "de_DE",
    ]
  }

  @MainActor
  final class Fixture {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let consent = ReportFiles.Consent(since: Date(timeIntervalSinceNow: -40 * 86_400))
    let sender: SentrySender
    var cache: URL { folder.appending(path: "Sentry") }

    init(offline: Bool = false) {
      SentryStub.reset(offline: offline)
      sender = SentrySender(
        address: SentryStub.address, folder: folder.appending(path: "Sentry"),
        protocols: [SentryStub.self])
    }

    func start() async { await sender.start(consent, logSize: .under3000) }

    func end() {
      sender.stop()
      try? FileManager.default.removeItem(at: folder)
    }

    /// Every file Sentry keeps, with its text.
    var files: [String] {
      let all = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil)
      return (all?.compactMap { $0 as? URL } ?? []).compactMap { file in
        (try? Data(contentsOf: file)).map {
          "\(file.path)\n\(String(bytes: $0, encoding: .isoLatin1) ?? "")"
        }
      }
    }
  }

  static func wait(_ seconds: Int = 20, until done: () -> Bool) async throws {
    for _ in 0..<(seconds * 20) where !done() { try await Task.sleep(for: .milliseconds(50)) }
    try #require(done())
  }

  static func clean(_ text: String) -> [String] { Planted.all.filter { text.contains($0) } }

  @Test func plantedPrivateValuesStayHere() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.configureScope { scope in
      scope.setUser(Self.user)
      scope.setTag(value: Planted.name, key: "name")
      scope.setExtra(value: Planted.note, key: "note")
      scope.setContext(value: ["entry": Planted.note], key: "log")
      scope.setFingerprint([Planted.note])
      scope.addAttachment(Attachment(data: Data(Planted.note.utf8), filename: Planted.path))
      scope.setAttribute(value: Planted.name, key: "name")
    }
    let crumb = Breadcrumb(level: .info, category: "http")
    crumb.setData(value: Planted.address, key: "url")
    SentrySDK.addBreadcrumb(crumb)
    SentrySDK.capture(event: Self.event)
    SentrySDK.capture(error: NSError(domain: Planted.note, code: 1, userInfo: ["id": Planted.id]))
    SentrySDK.capture(message: Planted.note)
    SentrySDK.logger.error(Planted.note)
    SentrySDK.startTransaction(name: Planted.address, operation: Planted.name).finish()
    SentrySDK.metrics.count(Planted.name, value: 1)
    SentrySDK.metrics.count(
      ReportFilter.used, value: 1,
      options: .init(attributes: [
        "feature": Planted.note, "name": Planted.name, "user.email": Planted.name,
        "sentry.release": Planted.note, "device.model": Planted.name,
      ]))

    try await Self.wait { SentryStub.received.contains { $0.contains("EXC_BAD_ACCESS") } }
    try await Self.wait { SentryStub.received.contains { $0.contains(ReportFilter.used) } }
    let sent = SentryStub.received.joined(separator: "\n")
    #expect(Self.clean(sent) == [])
    #expect(fixture.files.flatMap(Self.clean) == [])

    let event = try Self.item("EXC_BAD_ACCESS")
    #expect(
      Set(event.keys).isSubset(of: [
        "event_id", "timestamp", "platform", "level", "release", "dist", "environment", "user",
        "tags", "sdk", "contexts", "exception", "threads", "debug_meta",
      ]), "\(event.keys.sorted())")
    #expect(event["release"] as? String == "com.kivarsha.changelog@1.0+77")
    #expect(event["tags"] as? [String: String] == ["log_size": "under_3000"])
    #expect(
      event["user"] as? [String: String] == ["id": fixture.consent.id.uuidString.lowercased()])
    // The day, without its hour.
    let time = try #require(event["timestamp"] as? Double)
    #expect(time.truncatingRemainder(dividingBy: 86_400) == 0)
    let stack = try Self.stack(event)
    #expect(stack["registers"] == nil || (stack["registers"] as? [String: String])?.isEmpty == true)
    let frames = try #require(stack["frames"] as? [[String: Any]])
    #expect(frames.count == 1, "The one outside every binary is gone")
    #expect(frames[0]["instruction_addr"] as? String == "0x0000000100004000")
    #expect(frames[0]["package"] as? String == "Changelog")
  }

  /// As iOS leaves it after a real crash: Sentry reads the file at the next start.
  @Test func aCrashKeepsItsKindAndPlaceOnly() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    let bundle = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Unknown"
    let reports = fixture.cache.appending(path: "SentryCrash/\(bundle)/Reports")
    try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
    // Sentry's reader has no room for a file without the line breaks its writer makes.
    try JSONSerialization.data(withJSONObject: Self.crash, options: .prettyPrinted)
      .write(to: reports.appending(path: "\(bundle)-report-0000000000000001.json"))
    await fixture.start()

    try await Self.wait { SentryStub.received.contains { $0.contains("EXC_BREAKPOINT") } }
    #expect(Self.clean(SentryStub.received.joined()) == [])
    let event = try Self.item("EXC_BREAKPOINT")
    #expect(event["level"] as? String == "fatal")
    #expect((try Self.stack(event)["frames"] as? [Any])?.count == 1)
    try await Self.wait { fixture.files.allSatisfy { Self.clean($0).isEmpty } }
  }

  @Test func aDayGoesOutWithoutItsHoursAndWithoutHowOften() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var day = ReportDay(Date(timeIntervalSinceNow: -2 * 86_400), calendar: calendar)
    _ = day.use(.ring)
    for time in [120.0, 410, 980] { day.add(.ringSave, time) }
    fixture.sender.send([day])
    try await Self.wait { SentryStub.received.contains { $0.contains("app.speed.ring_save") } }
    let metrics = try #require(Self.item("app.speed.ring_save")["items"] as? [[String: Any]])
    #expect(
      metrics.compactMap { $0["name"] as? String }.sorted() == [
        "app.speed.ring_save", "app.speed.ring_save", "app.used",
      ])
    #expect(metrics.compactMap { $0["value"] as? Double }.sorted() == [1, 400, 1000])
    for metric in metrics {
      let time = try #require(metric["timestamp"] as? Double)
      #expect(time == day.date.timeIntervalSince1970)
      #expect(time.truncatingRemainder(dividingBy: 86_400) == 0)
      let attributes = try #require(metric["attributes"] as? [String: [String: Any]])
      #expect(
        Set(attributes.keys).isSubset(of: [
          "feature", "of_day", "log_size", "user.id", "sentry.environment", "sentry.release",
          "sentry.sdk.name", "sentry.sdk.version", "os.name", "os.version", "device.model",
          "device.family",
        ]), "\(attributes.keys.sorted())")
    }
  }

  /// iOS reports what it saw before the yes, and a day that began before it.
  @Test func nothingFromBeforeTheYes() {
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let filter = ReportFilter(.init(since: now), logSize: .more)
    let event = Self.event
    event.timestamp = now.addingTimeInterval(-60)
    #expect(filter.event(event) == nil)
    event.timestamp = now.addingTimeInterval(60)
    #expect(filter.event(event) != nil)
  }

  /// What went wrong, in iOS's own numbers. Any other message stays here.
  @Test(arguments: [
    ("MXHangDiagnostic", "MXHangDiagnostic hangDuration:1.25 sec", true),
    ("MXCrashDiagnostic", "MachException Type:1 Code:1 Signal:11", true),
    ("MXCrashDiagnostic", "MachException Type:nil Code:nil Signal:6", true),
    ("NSRangeException", "index 120 beyond bounds of \(Planted.name)", false),
    ("EXC_BREAKPOINT", "MachException Type:1 Code:1 Signal:11 \(Planted.note)", false),
  ])
  func onlyNumbersOfIOSPassAsAMessage(_ type: String, _ message: String, passes: Bool) throws {
    let event = Self.event
    event.exceptions?[0].type = type
    event.exceptions?[0].value = message
    event.debugMeta?[0].imageSize = nil
    let filter = ReportFilter(.init(since: .distantPast), logSize: .more)
    let clean = try #require(filter.event(event)?.exceptions?.first)
    #expect(clean.type == type)
    #expect(clean.value == (passes ? message : nil))
    #expect(clean.stacktrace?.frames.count == 1, "iOS doesn't say how long a binary is")
  }

  @Test func offlineItWaitsCleanAndSwitchingOffDeletesIt() async throws {
    let fixture = Fixture(offline: true)
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.capture(event: Self.event)
    try await Self.wait { !SentryStub.received.isEmpty }
    try await Self.wait { fixture.files.contains { $0.contains("EXC_BAD_ACCESS") } }
    #expect(fixture.files.flatMap(Self.clean) == [])

    SentryStub.reset()
    fixture.sender.stop()
    SentrySDK.capture(event: Self.event)
    SentrySDK.metrics.count(ReportFilter.used, value: 1)
    try await Self.wait { !FileManager.default.fileExists(atPath: fixture.cache.path) }
    try await Task.sleep(for: .seconds(4))
    #expect(SentryStub.received.isEmpty, "Switching off must not send what waits")
    #expect(!FileManager.default.fileExists(atPath: fixture.cache.path))
  }

  @Test func whatSentryCouldDoByItselfIsOff() {
    let options = SentrySender.options(
      address: SentryStub.address, path: "/tmp", filter: .init(.init(since: .now), logSize: .more))
    #expect(
      ![
        options.sendDefaultPii, options.enableSwizzling, options.enableAutoSessionTracking,
        options.enableNetworkTracking, options.enableNetworkBreadcrumbs,
        options.enableCaptureFailedRequests, options.enableAutoBreadcrumbTracking,
        options.enableFileIOTracing, options.enableCoreDataTracing,
        options.enableAutoPerformanceTracing, options.enableMemoryIntrospection,
        options.enableMetricKitRawPayload, options.enableWatchdogTerminationTracking,
        options.enableAppHangTracking, options.enableLogs, options.sendClientReports,
        options.enableScopePersistence, options.isTracingEnabled,
      ].contains(true))
  }
}

extension ReportPrivacyTests {
  /// The JSON object in what was sent that holds this text.
  static func item(_ text: String) throws -> [String: Any] {
    let lines = SentryStub.received.flatMap { $0.split(separator: "\n") }
    let line = try #require(lines.first { $0.hasPrefix("{") && $0.contains(text) })
    return try #require(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  static func stack(_ event: [String: Any]) throws -> [String: Any] {
    let values = try #require((event["exception"] as? [String: Any])?["values"] as? [[String: Any]])
    return try #require(values.first?["stacktrace"] as? [String: Any])
  }

  static var user: User {
    let user = User(userId: Planted.id)
    (user.name, user.username, user.email) = (Planted.name, Planted.name, "planted@example.com")
    user.ipAddress = "203.0.113.7"
    user.data = ["note": Planted.note]
    return user
  }

  static var event: Event {
    let event = Event(level: .error)
    event.timestamp = Date(timeIntervalSinceNow: -3_700)
    event.releaseName = "com.kivarsha.changelog@1.0+77"
    event.message = SentryMessage(formatted: Planted.note)
    event.error = NSError(domain: Planted.note, code: 1)
    event.logger = Planted.name
    event.serverName = Planted.name
    event.transaction = Planted.address
    event.fingerprint = [Planted.note]
    event.modules = [Planted.name: Planted.id]
    event.tags = ["log": Planted.id]
    event.extra = ["entry": Planted.note]
    event.user = user
    event.context = [
      "app": [
        "app_version": Planted.note, "view_names": [Planted.name], "app_start_time": "planted",
      ],
      "device": ["name": Planted.name, "locale": "de_DE", "model": Planted.name],
      "culture": ["timezone": "Europe/Berlin"], "log": ["entry": Planted.note],
    ]
    let request = SentryRequest()
    request.url = Planted.address
    request.headers = ["apikey": Planted.key]
    event.request = request
    let crumb = Breadcrumb(level: .info, category: Planted.name)
    crumb.message = Planted.note
    event.breadcrumbs = [crumb]
    event.exceptions = [failure]
    let thread = SentryThread(threadId: 1)
    thread.name = Planted.address
    thread.stacktrace = failure.stacktrace
    event.threads = [thread]
    let image = DebugMeta()
    image.debugID = "0B0B0B0B-1111-4222-8333-444444444444"
    image.type = "macho"
    image.imageAddress = "0x0000000100000000"
    image.imageSize = 0x10_0000
    image.codeFile =
      "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog"
    event.debugMeta = [image]
    return event
  }

  static var failure: Exception {
    let failure = Exception(value: "Fatal error: \(Planted.note)", type: "EXC_BAD_ACCESS")
    failure.module = Planted.name
    let mechanism = Mechanism(type: "mach")
    mechanism.desc = Planted.note
    mechanism.data = ["crash_info_messages": [Planted.note]]
    mechanism.helpLink = Planted.address
    let meta = MechanismContext()
    meta.machException = ["subcode": Planted.register, "name": Planted.name]
    mechanism.meta = meta
    failure.mechanism = mechanism
    let frame = Frame()
    frame.imageAddress = "0x0000000100000000"
    frame.instructionAddress = "0x0000000100004000"
    frame.package =
      "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog"
    (frame.function, frame.module, frame.fileName) = (Planted.note, Planted.name, Planted.path)
    (frame.contextLine, frame.preContext, frame.postContext) = (
      Planted.note, [Planted.note], [Planted.note]
    )
    frame.vars = ["entry": Planted.note]
    let junk = Frame()
    junk.instructionAddress = Planted.register
    junk.imageAddress = "0x0000000000000000"
    failure.stacktrace = SentryStacktrace(
      frames: [frame, junk], registers: ["x0": Planted.register])
    return failure
  }

  /// The fields of a crash report file that can hold something, filled in.
  static var crash: [String: Any] {
    let thread: [String: Any] = [
      "index": 0, "crashed": true, "current_thread": true, "name": Planted.address,
      "dispatch_queue": Planted.name,
      "registers": ["basic": ["x0": 0x656d_614e_7473_6554 as UInt64]],
      "backtrace": [
        "contents": [
          ["instruction_addr": 0x1_0000_4000, "symbol_name": Planted.note],
          ["instruction_addr": 0x656d_614e_7473_6554 as UInt64],
        ]
      ],
      "notable_addresses": [
        "x0": ["address": 1, "type": "string", "value": Planted.note]
      ],
      "stack": ["contents": Planted.note],
    ]
    return [
      "report": [
        "timestamp": Int(Date.now.timeIntervalSince1970) - 3_700, "id": Planted.id,
        "process_name": "Changelog",
      ],
      "binary_images": [
        [
          "image_addr": 0x1_0000_0000, "image_size": 0x10_0000, "image_vmaddr": 0x1_0000_0000,
          "uuid": "0B0B0B0B-1111-4222-8333-444444444444",
          "name":
            "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog",
          "crash_info_message": "Fatal error: \(Planted.note)",
        ] as [String: Any]
      ],
      "crash": [
        "diagnosis": Planted.note, "threads": [thread],
        "error": [
          "type": "mach", "reason": Planted.note,
          "mach": [
            "exception": 6, "exception_name": "EXC_BREAKPOINT", "code": 1,
            "subcode": 0x656d_614e_7473_6554 as UInt64,
          ], "signal": ["signal": 5, "name": "SIGTRAP", "code": 0],
        ] as [String: Any],
      ],
      "system": ["application_stats": ["application_in_foreground": true]],
      "user": [
        "release": "com.kivarsha.changelog@1.0+77", "tags": ["name": Planted.name],
        "extra": ["note": Planted.note],
        "user": ["id": Planted.id, "email": "planted@example.com"],
        "breadcrumbs": [["category": "http", "data": ["url": Planted.address]]],
        "context": ["culture": ["timezone": "Europe/Berlin"], "log": ["entry": Planted.note]],
      ] as [String: Any],
    ]
  }
}
