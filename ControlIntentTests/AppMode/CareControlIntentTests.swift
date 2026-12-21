import Foundation
import Synchronization
import Testing

@testable import Core

@MainActor
struct CareControlIntentTests {
  private final class FlagProbe: Sendable {
    private let storage = Mutex<[Bool]>([])
    var writes: [Bool] { storage.withLock { $0 } }
    func publish(_ value: Bool) { storage.withLock { $0.append(value) } }
  }

  @MainActor private struct Fixture {
    let suite: String
    let url: URL
    let env: ShortcutEnvironment
    let flags = FlagProbe()

    init(readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil) throws {
      let suite = UUID().uuidString
      self.suite = suite
      url = FileManager.default.temporaryDirectory.appending(path: "\(suite)/events.jsonl")
      let publisher = SnapshotPublisher(
        write: { _ in }, reload: {}, publishNursingRunning: flags.publish)
      let journal: Journal
      if let readBack {
        journal = Journal(url: url, readBack: readBack)
      } else {
        journal = Journal(url: url)
      }
      env = ShortcutEnvironment(
        journal: journal, defaults: try #require(UserDefaults(suiteName: suite)),
        publisher: publisher, protectedDataAvailable: { false })
    }

    func cleanUp() {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      env.defaults.removePersistentDomain(forName: suite)
    }
  }

  private func nursing(_ value: Bool) -> NursingControlIntent {
    var intent = NursingControlIntent()
    intent.value = value
    return intent
  }

  @Test func quickLogStopsOnlyTheRequestedSession() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let env = fixture.env
    for action: QuickLogAction in [.startNursing, .startPumping, .wet, .dirty, .stopPumping] {
      try await QuickLogIntent(action: action).save(env: env) { .real }
    }
    let events = try await env.journal.load()
    try #require(events.count == 5)
    #expect(
      events.map(\.kind) == [
        .nursingStart(side: nil), .pumpStart, .diaper(.wet), .diaper(.dirty),
        .pumpStop(startID: events[1].id),
      ])
    let stop = QuickLogIntent(action: .stopNursing)
    try await stop.save(env: env) { .real }
    let finished = try await env.journal.load()
    #expect(finished.last?.kind == .nursingStop(startID: events[0].id))
    await #expect(throws: CareIntentError.self) { try await stop.save(env: env) { .real } }
    #expect(fixture.flags.writes == [true, true, true, true, true, false])
  }

  @Test func quickLogRejectsStaleRealButtonsAndUnverifiedSaves() async throws {
    let fixture = try Fixture(readBack: { _, _ in Data() })
    defer { fixture.cleanUp() }
    let intent = QuickLogIntent(action: .wet)
    for mode: CareWidgetFile.Mode? in [.practice, .membershipPractice, nil] {
      await #expect(throws: CareIntentError.self) {
        try await intent.save(env: fixture.env) { mode }
      }
    }
    let before = try await fixture.env.journal.load()
    #expect(before.isEmpty)
    await #expect(throws: CareIntentError.self) {
      try await intent.save(env: fixture.env) { .real }
    }
    #expect(fixture.flags.writes.isEmpty)
  }

  @Test func publicationReloadsAllJournalWidgets() {
    var kinds: [String] = []
    SnapshotPublisher.reloadWidgets { kinds.append($0) }
    #expect(
      kinds.sorted()
        == [
          "ChangelogCareTimes", "ChangelogLastDiaper", "ChangelogLastFeed", "ChangelogNextFeed",
          "ChangelogQuickLog",
        ])
  }

  @Test func repeatedToggleSavesOneStartAndMatchingStop() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let env = fixture.env
    let started = try await nursing(true).reply(env: env)
    #expect(started == "Feed saved.")
    let duplicate = try await nursing(true).reply(env: env)
    #expect(duplicate == "A feed is already running.")
    let starts = try await env.journal.load()
    #expect(starts.map(\.kind) == [.nursingStart(side: nil)])
    let first = try #require(starts.first)

    let stopped = try await nursing(false).reply(env: env)
    let idle = try await nursing(false).reply(env: env)
    #expect(stopped == "Feed saved.")
    #expect(idle == "No feed is running.")
    let events = try await env.journal.load()
    #expect(events.first == first)
    #expect(events.map(\.kind) == [first.kind, .nursingStop(startID: first.id)])
    #expect(fixture.flags.writes == [true, false])
  }

  @Test(arguments: [false, true])
  func staleStopNeverStopsAReplacement(restarted: Bool) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let env = fixture.env
    let start = CareEvent(kind: .nursingStart(side: nil))
    try await env.journal.append(start)
    try await env.journal.append(CareEvent(kind: .nursingStop(startID: start.id)))
    if restarted { try await env.journal.append(CareEvent(kind: .nursingStart(side: .left))) }
    let before = try await env.journal.load()
    let reply = try await nursing(false).stop(observedID: start.id, env: env)
    let expected =
      restarted ? "The running feed changed. Open Changelog to check." : "No feed is running."
    #expect(reply == expected)
    let after = try await env.journal.load()
    #expect(after == before)
    #expect(fixture.flags.writes.isEmpty)
  }

  @Test func unconfiguredDiaperHasNoAction() {
    let configuration = DiaperControlConfiguration()
    #expect(configuration.action == nil)
  }

  @Test(arguments: [DiaperKindOption.wet, .dirty, .mixed])
  func savesConfiguredDiaper(kind: DiaperKindOption) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    var configuration = DiaperControlConfiguration()
    configuration.kind = kind
    let intent = try #require(configuration.action)
    let expectedKind = try #require(DiaperKind(rawValue: kind.rawValue))
    let reply = try await intent.reply(env: fixture.env)
    #expect(reply == "\(kind.rawValue.capitalized) diaper saved.")
    let events = try await fixture.env.journal.load()
    #expect(events.map(\.kind) == [.diaper(expectedKind)])
    #expect(fixture.flags.writes == [false])
  }

  @Test func unreadableJournalIsNotIdle() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    _ = try await fixture.env.journal.load()
    let invalid = Data("invalid\n".utf8)
    try invalid.write(to: fixture.url)
    let error = await #expect(throws: CareIntentError.self) {
      try await nursing(false).reply(env: fixture.env)
    }

    let bytes = try Data(contentsOf: fixture.url)
    #expect(error?.message == "Couldn't save the feed. Open Changelog to check.")
    #expect(bytes == invalid)
    #expect(fixture.flags.writes.isEmpty)
  }

  @Test func unverifiedWritesNeverConfirmOrPublish() async throws {
    let fixture = try Fixture(readBack: { _, _ in Data() })
    defer { fixture.cleanUp() }
    let feed = await #expect(throws: CareIntentError.self) {
      try await nursing(true).reply(env: fixture.env)
    }
    let diaper = await #expect(throws: CareIntentError.self) {
      try await LogDiaperControlIntent(kind: .dirty).reply(env: fixture.env)
    }
    #expect(feed?.message == "Couldn't save the feed. Open Changelog to check.")
    #expect(diaper?.message == "Couldn't save the diaper. Open Changelog to check.")
    let events = try await fixture.env.journal.load()
    #expect(events.map(\.kind) == [.nursingStart(side: nil), .diaper(.dirty)])
    #expect(fixture.flags.writes.isEmpty)
  }
}
