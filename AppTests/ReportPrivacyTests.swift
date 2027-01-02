import Foundation
@preconcurrency import SentryWithoutUIKit
import Testing

@testable import Core

/// The real Sentry, with a stub for its server. It is one per process, so these run one after the other.
@MainActor @Suite(.serialized)
struct ReportPrivacyTests {
  @MainActor
  final class Fixture {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let consent = ReportFiles.Consent(since: Date(timeIntervalSinceNow: -40 * 86_400))
    let sender: SentrySender
    var cache: URL { folder.appending(path: "Sentry") }

    init(_ network: SentryStub.Network = .works) {
      SentryStub.reset(network)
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
    SentrySDK.configureScope(Self.plant)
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
        ReportFilter.Noted.app: Planted.note, ReportFilter.Noted.logSize: Planted.name,
      ]))

    for text in ["EXC_BAD_ACCESS", ReportFilter.used] {
      try await Self.wait { SentryStub.received.contains { $0.contains(text) } }
    }
    let sent = SentryStub.received.joined(separator: "\n")
    let id = fixture.consent.id.uuidString.lowercased()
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
    #expect(event["user"] as? [String: String] == ["id": id])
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
    // Since then the app and iOS were updated.
    var day = ReportDay(
      Date(timeIntervalSinceNow: -2 * 86_400), calendar: calendar,
      version: .init(app: "com.kivarsha.changelog@1.0+12", system: "27.1"))
    day.logSize = .more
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
      let noted = ["sentry.release", "os.version", "log_size"].map {
        attributes[$0]?["value"] as? String
      }
      #expect(noted == ["com.kivarsha.changelog@1.0+12", "27.1", "3000_or_more"])
    }
  }

  /// The day on the iPhone, as for speed and features. Never a day that hasn't begun in UTC.
  @Test(arguments: [("America/Los_Angeles", -1), ("Europe/Berlin", 0), ("Pacific/Auckland", 0)])
  func aCrashHasTheDayOfThisIPhone(_ zone: String, days: Double) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let midnight = Date(timeIntervalSince1970: 1_798_761_600)
    let event = Self.event
    event.timestamp = midnight + 3_600
    let filter = ReportFilter(.init(since: .distantPast), logSize: .more, calendar: calendar)
    #expect(filter.event(event)?.timestamp == midnight + days * 86_400)
    event.timestamp = midnight + 20 * 3_600
    #expect(filter.event(event)?.timestamp == midnight)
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
    let fixture = Fixture(.offline)
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.capture(event: Self.event)
    try await Self.wait { !SentryStub.received.isEmpty }
    try await Self.wait { fixture.files.contains { $0.contains("EXC_BAD_ACCESS") } }
    #expect(fixture.files.flatMap(Self.clean) == [])

    #if os(iOS)
      #expect(FileManager.default.fileExists(atPath: SentrySender.log.path))
    #endif
    SentryStub.reset()
    fixture.sender.stop()
    SentrySDK.capture(event: Self.event)
    SentrySDK.metrics.count(ReportFilter.used, value: 1)
    try await Self.wait { !FileManager.default.fileExists(atPath: fixture.cache.path) }
    try await Task.sleep(for: .seconds(4))
    #expect(SentryStub.received.isEmpty, "Switching off must not send what waits")
    #expect(!FileManager.default.fileExists(atPath: fixture.cache.path))
    #expect(!FileManager.default.fileExists(atPath: SentrySender.log.path))
  }

  /// More than once: which start ends last is luck.
  @Test(arguments: 0..<8)
  func offAndOnAtOnceLeavesOnlyTheNewID(_ round: Int) async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    async let first: Void = fixture.start()
    // In the middle of the first start: the gate opens right before Sentry does.
    while !ReportGate.isOpen { await Task.yield() }
    fixture.sender.stop()
    let second = ReportFiles.Consent(since: fixture.consent.since)
    await fixture.sender.start(second, logSize: .more)
    await first
    SentrySDK.capture(event: Self.event)
    try await Self.wait { SentryStub.received.contains { $0.contains("EXC_BAD_ACCESS") } }
    let event = try Self.item("EXC_BAD_ACCESS")
    #expect(event["user"] as? [String: String] == ["id": second.id.uuidString.lowercased()])
    #expect(!SentryStub.received.joined().contains(fixture.consent.id.uuidString.lowercased()))
  }

  @Test func switchingOffEndsAnUploadThatRuns() async throws {
    let fixture = Fixture(.slow)
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.capture(event: Self.event)
    try await Self.wait { !SentryStub.received.isEmpty }
    #expect(SentryStub.ended == 0)
    fixture.sender.stop()
    try await Self.wait(2) { SentryStub.ended == 1 }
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
}
