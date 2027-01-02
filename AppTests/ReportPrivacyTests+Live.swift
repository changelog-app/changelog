import Foundation
@preconcurrency import SentryWithoutUIKit
import Testing

@testable import Core

/// Problems, traces, profiles and sessions, each through the real Sentry.
extension ReportPrivacyTests {
  @Test func aProblemSaysWhatAndWhy() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    fixture.say(
      .problem(.askServer, ReportCause(SyncFailure.unavailable, status: 503), .startLog))
    try await Self.wait { SentryStub.received.contains { $0.contains("fingerprint") } }
    let event = try Self.item("fingerprint")
    let cause = "SyncFailure unavailable, HTTP 503"
    #expect(event["fingerprint"] as? [String] == ["ask server", cause])
    #expect(
      event["tags"] as? [String: String] == [
        "cause": cause, "request": "start_log", "times": "1",
      ])
    #expect(event["threads"] == nil && event["debug_meta"] == nil)
    let values = (event["exception"] as? [String: Any])?["values"] as? [[String: Any]]
    #expect(values?.first?["type"] as? String == "ask server")
    #expect(values?.first?["value"] as? String == cause)
    // The same in the log, where what led to it stands.
    try await Self.wait { SentryStub.received.contains { $0.contains("\"body\"") } }
    let log = try #require((Self.item("\"body\"")["items"] as? [[String: Any]])?.first)
    #expect(log["body"] as? String == "problem")
    #expect(log["level"] as? String == "error")
    #expect(log["timestamp"] as? Double == Planted.time.timeIntervalSince1970)
    #expect(Self.text(log, "problem") == "ask server")
    #expect(Self.text(log, "user.id") == fixture.id)
    #expect(Self.text(log, "time") == nil)
  }

  @Test func aTraceSaysWhichStepTookHowLong() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    fixture.say(.timed(Self.timing), ReportProfile(Self.profile))
    try await Self.wait { SentryStub.received.contains { $0.contains("uncovered_ms") } }
    let event = try Self.item("uncovered_ms")
    #expect(
      Set(event.keys).isSubset(of: [
        "event_id", "type", "transaction", "transaction_info", "platform", "release", "dist",
        "environment", "start_timestamp", "timestamp", "user", "sdk", "contexts", "tags", "spans",
      ]), "\(event.keys.sorted())")
    #expect(event["transaction"] as? String == "save from ring")
    #expect(event["start_timestamp"] as? Double == Planted.time.timeIntervalSince1970)
    let user = try #require(event["user"] as? [String: Any])
    #expect(user.count == 2 && user["id"] as? String == fixture.id)
    #expect((user["geo"] as? [String: Any])?.isEmpty == true, "Else Sentry adds the city")
    let root = try #require((event["contexts"] as? [String: Any])?["trace"] as? [String: Any])
    let data = try #require(root["data"] as? [String: Any])
    #expect(data["uncovered_ms"] as? Int == 100)
    #expect(data["low_power"] as? String == "yes")
    let spans = try #require(event["spans"] as? [[String: Any]])
    #expect(spans.map { $0["description"] as? String } == ["write entry", "read back"])
    #expect(spans.map { $0["op"] as? String } == ["background", "main thread"])
    #expect(spans[0]["parent_span_id"] as? String == root["span_id"] as? String)
    #expect(spans[1]["parent_span_id"] as? String == spans[0]["span_id"] as? String)
    #expect(
      (spans[0]["data"] as? [String: Int]) == ["bytes": 100_000], "Not the length of an entry")
  }

  /// What the sampler hands over, with something private in each field. Only addresses in loaded code go on.
  @Test func aProfileIsTimesThreadsAndAddresses() async throws {
    let clean = try #require(ReportProfile(Self.profile))
    #expect(Self.clean("\(clean.fields)") == [Planted.register], "Until the binaries are known")
    let inside = clean.inside { $0 == "0x0000000100004000" }
    #expect(Self.clean("\(inside.fields)") == [])
    #expect(inside.frames == ["0x0000000100004000"])
    #expect(inside.stacks == [[0]])
    #expect(
      inside.threads == [
        "259": .init(name: "main", priority: 31), "771": .init(name: nil, priority: nil),
      ])
  }

  /// A real one, of this process.
  @Test func aRealProfileHasNothingElse() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    let profiler = ReportProfiler(.sentry, now: { ReportProfiler.end - 1 }, toss: { true })
    profiler.hide(false)
    var timing = Self.timing
    profiler.start(timing.id, .openApp)
    var sum = 0.0
    let until = ContinuousClock.now + .milliseconds(400)
    while ContinuousClock.now < until { sum += Double.random(in: 0...1).squareRoot() }
    timing.words[.profiled] = .yes
    let profile = try #require(profiler.collect(timing), "No samples after \(sum)")
    fixture.say(.timed(timing), profile)
    try await Self.wait { SentryStub.received.contains { $0.contains("active_thread_id") } }
    let sent = try Self.item("active_thread_id")
    #expect(
      Set(sent.keys).isSubset(of: [
        "event_id", "version", "timestamp", "platform", "environment", "release", "os", "device",
        "transaction", "debug_meta", "profile",
      ]), "\(sent.keys.sorted())")
    #expect((sent["device"] as? [String: Any])?["locale"] as? String == "und")
    let content = try #require(sent["profile"] as? [String: Any])
    #expect(Set(content.keys) == ["samples", "stacks", "frames", "thread_metadata"])
    let frames = try #require(content["frames"] as? [[String: String]])
    #expect(!frames.isEmpty && frames.allSatisfy { Array($0.keys) == ["instruction_addr"] })
    let images = try #require(
      (sent["debug_meta"] as? [String: Any])?["images"] as? [[String: Any]])
    #expect(
      !images.isEmpty && images.allSatisfy { ($0["code_file"] as? String)?.contains("/") != true })
  }

  /// Sentry's trial ends then, and every profile after it would cost battery for nothing.
  @Test func nothingIsLookedAtAfterTheTrial() {
    nonisolated(unsafe) var starts = 0
    var sampler = ReportProfiler.Sampler.none
    sampler.start = { _ in
      starts += 1
      return 0
    }
    ReportProfiler(sampler, now: { ReportProfiler.end }, toss: { true }).start(UUID(), .openApp)
    #expect(starts == 0)
    let profiler = ReportProfiler(
      sampler, now: { ReportProfiler.end - 1 }, toss: { true })
    for trace in ReportTrace.allCases { profiler.start(UUID(), trace) }
    #expect(starts == 3, "Functions of a drawer, a save or a pass after it name what was logged")
  }

  /// Its functions would tell that a feed runs, and a missing profile alone must not.
  @Test func whileATimerRunsNothingWasLookedAt() {
    nonisolated(unsafe) let seen = Self.profile
    var sampler = ReportProfiler.Sampler.none
    sampler.collect = { _, _, _ in seen }
    let profiler = ReportProfiler(
      sampler, now: { ReportProfiler.end - 1 }, toss: { true })
    for (hides, isThere) in [(true, false), (false, true)] {
      profiler.hide(hides)
      profiler.start(Self.timing.id, .openApp)
      #expect((profiler.collect(Self.timing) != nil) == isThere)
    }
    // Only in between.
    profiler.start(Self.timing.id, .openApp)
    profiler.hide(true)
    profiler.hide(false)
    #expect(profiler.collect(Self.timing) == nil)
    var tosses = 0
    sampler.start = { _ in 7 }
    let some = ReportProfiler(
      sampler, now: { ReportProfiler.end - 1 },
      toss: {
        tosses += 1
        return false
      })
    some.hide(false)
    some.start(Self.timing.id, .openApp)
    #expect(tosses == 1 && some.collect(Self.timing) == nil)
  }

  /// Sentry counts crash-free sessions from these. They name the reports' own ID and no second one.
  @Test func aSessionIsATimeOnTheScreen() async throws {
    let fixture = Fixture()
    defer { fixture.end() }
    await fixture.start()
    SentrySDK.configureScope(Self.plant)
    fixture.sender.screen(true)
    fixture.sender.screen(false)
    try await Self.wait { SentryStub.received.contains { $0.contains("\"exited\"") } }
    let session = try Self.item("\"exited\"")
    #expect(session["did"] as? String == fixture.id)
    #expect(
      Set(session.keys).isSubset(of: [
        "sid", "did", "init", "status", "errors", "started", "timestamp", "duration", "seq",
        "attrs",
      ]), "\(session.keys.sorted())")
    #expect(Self.clean(SentryStub.received.joined()) == [])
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

  static func text(_ item: [String: Any], _ name: String) -> String? {
    ((item["attributes"] as? [String: Any])?[name] as? [String: Any])?["value"] as? String
  }
}
