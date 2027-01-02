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
    /// Where Sentry itself writes after this yes.
    var home: URL { cache.appending(path: id) }
    var id: String { consent.id.uuidString.lowercased() }

    init(_ network: SentryStub.Network = .works) {
      SentryStub.reset(network)
      sender = SentrySender(
        address: SentryStub.address, folder: folder.appending(path: "Sentry"),
        protocols: [SentryStub.self])
    }

    func start() async { await sender.start(consent) }

    func say(_ item: ReportItem, _ profile: ReportProfile? = nil) {
      sender.send(ReportSaid(item: item, time: Planted.time, profile: profile), times: 1)
    }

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

  /// Everything a mistake of ours could hand to Sentry, in every kind of report.
  @Test func plantedPrivateValuesStayHere() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.configureScope(Self.plant)
    SentrySDK.addBreadcrumb(Self.crumb(Planted.name))
    SentrySDK.addBreadcrumb(Self.crumb(ReportNote.page.rawValue))
    SentrySDK.capture(event: Self.event)
    SentrySDK.capture(event: Self.problem)
    SentrySDK.capture(error: NSError(domain: Planted.note, code: 1, userInfo: ["id": Planted.id]))
    SentrySDK.capture(message: Planted.note)
    SentrySDK.logger.error(Planted.note)
    SentrySDK.logger.info(ReportNote.saved.rawValue, attributes: Self.fields)
    let trace = SentrySDK.startTransaction(name: Planted.address, operation: Planted.name)
    trace.startChild(operation: Planted.note, description: Planted.note).finish()
    trace.finish()
    SentrySDK.startTransaction(name: ReportTrace.openApp.rawValue, operation: "app").finish()
    SentrySDK.metrics.count(Planted.name, value: 1)
    SentrySDK.metrics.count(
      ReportFilter.used, value: 1,
      options: .init(
        unit: .generic(Planted.name),
        attributes: [
          "feature": Planted.note, "name": Planted.name, "user.email": Planted.name,
          "sentry.release": Planted.note, "device.model": Planted.name,
        ]))
    SentrySDK.startSession()
    SentrySDK.endSession()
    fixture.say(.timed(Self.timing), ReportProfile(Self.profile))

    let all = [
      "EXC_BAD_ACCESS", "save key", ReportFilter.used, "\"body\"", "\"sid\"", "uncovered_ms",
    ]
    for text in all {
      try await Self.wait { SentryStub.received.contains { $0.contains(text) } }
    }
    let sent = SentryStub.received.joined(separator: "\n")
    #expect(Self.clean(sent) == [])
    #expect(fixture.files.flatMap(Self.clean) == [])
    let traces = sent.split(separator: "\n").filter { $0.contains(#""type":"transaction""#) }
    #expect(traces.count(where: { $0.contains("event_id") }) == 1, "Only ours")
  }

  @Test func aCrashSaysWhereAndWhen() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    fixture.say(.note(.page, [.page: .trends]))
    let sample = Self.event
    // Else Sentry takes these for the steps before it.
    sample.breadcrumbs = nil
    SentrySDK.capture(event: sample)
    try await Self.wait { SentryStub.received.contains { $0.contains("EXC_BAD_ACCESS") } }
    let event = try Self.item("EXC_BAD_ACCESS")
    #expect(
      Set(event.keys).isSubset(of: [
        "event_id", "timestamp", "platform", "level", "release", "dist", "environment", "user",
        "sdk", "contexts", "exception", "threads", "debug_meta", "breadcrumbs",
      ]), "\(event.keys.sorted())")
    #expect(event["release"] as? String == "com.kivarsha.changelog@1.0+77")
    #expect(event["user"] as? [String: String] == ["id": fixture.id])
    let time = try #require(event["timestamp"] as? Double)
    #expect(abs(time - (sample.timestamp?.timeIntervalSince1970 ?? 0)) < 1)
    let crumbs = try #require(event["breadcrumbs"] as? [[String: Any]])
    #expect(crumbs.map { $0["category"] as? String } == ["page"])
    #expect(crumbs.first?["data"] as? [String: String] == ["page": "trends"])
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
    let reports = fixture.home.appending(path: "SentryCrash/\(bundle)/Reports")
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

  /// iOS reports what it saw before the yes, too.
  @Test func nothingFromBeforeTheYes() {
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let filter = ReportFilter(.init(since: now))
    let event = Self.event
    event.timestamp = now.addingTimeInterval(-60)
    #expect(filter.event(event) == nil)
    event.timestamp = now.addingTimeInterval(60)
    #expect(filter.event(event) != nil)
  }

  /// What went wrong, in iOS's own numbers. Any other message stays here.
  @Test(arguments: [
    ("MXHangDiagnostic", "MXHangDiagnostic hangDuration:1.25 sec", true),
    ("MXAppLaunchDiagnostic", "MXAppLaunchDiagnostic launchDuration:4.1 sec", true),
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
    let filter = ReportFilter(.init(since: .distantPast))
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
    fixture.say(.timed(Self.timing))
    try await Self.wait { !SentryStub.received.isEmpty }
    for text in ["EXC_BAD_ACCESS", "uncovered_ms"] {
      try await Self.wait { fixture.files.contains { $0.contains(text) } }
    }
    #expect(fixture.files.flatMap(Self.clean) == [])

    #if os(iOS)
      #expect(FileManager.default.fileExists(atPath: SentrySender.log.path))
    #endif
    SentryStub.reset()
    fixture.sender.stop()
    SentrySDK.capture(event: Self.event)
    SentrySDK.metrics.count(ReportFilter.used, value: 1)
    fixture.say(.timed(Self.timing))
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
    let id = second.id.uuidString.lowercased()
    await fixture.sender.start(second)
    await first
    SentrySDK.capture(event: Self.event)
    fixture.sender.screen(true)
    for text in ["EXC_BAD_ACCESS", "\"sid\""] {
      try await Self.wait { SentryStub.received.contains { $0.contains(text) } }
    }
    #expect(try Self.item("EXC_BAD_ACCESS")["user"] as? [String: String] == ["id": id])
    #expect(try Self.item("\"sid\"")["did"] as? String == id)
    #expect(!SentryStub.received.joined().contains(fixture.id))
  }

  /// Sentry can't end while it starts. It does right after, and leaves nothing.
  @Test func offWhileItStartsLeavesNothingRunning() async {
    let fixture = Fixture()
    defer { fixture.end() }
    async let start: Void = fixture.start()
    while !ReportGate.isOpen { await Task.yield() }
    fixture.sender.stop()
    await start
    #expect(!SentrySDK.isEnabled)
    #expect(!FileManager.default.fileExists(atPath: fixture.cache.path))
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
      address: SentryStub.address, path: "/tmp", filter: .init(.init(since: .now)))
    #expect(
      ![
        options.sendDefaultPii, options.enableSwizzling, options.enableAutoSessionTracking,
        options.enableNetworkTracking, options.enableNetworkBreadcrumbs,
        options.enableCaptureFailedRequests, options.enableAutoBreadcrumbTracking,
        options.enableFileIOTracing, options.enableCoreDataTracing,
        options.enableAutoPerformanceTracing, options.enableMemoryIntrospection,
        options.enableMetricKitRawPayload, options.enableWatchdogTerminationTracking,
        options.enableAppHangTracking, options.sendClientReports,
        options.enableScopePersistence, options.isTracingEnabled,
      ].contains(true))
  }
}
