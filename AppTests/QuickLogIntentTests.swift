import Foundation
import Testing

@testable import Core

@MainActor
struct QuickLogIntentTests {
  @MainActor private struct Fixture {
    let suite: String
    let url: URL
    let env: ShortcutEnvironment

    init(readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil) throws {
      let suite = UUID().uuidString
      self.suite = suite
      url = FileManager.default.temporaryDirectory.appending(path: "\(suite)/events.jsonl")
      let journal: Journal
      if let readBack {
        journal = Journal(url: url, readBack: readBack)
      } else {
        journal = Journal(url: url)
      }
      env = ShortcutEnvironment(
        journal: journal, defaults: try #require(UserDefaults(suiteName: suite)),
        publisher: SnapshotPublisher(write: { _ in }, reload: {}),
        protectedDataAvailable: { false })
    }

    func cleanUp() {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      env.defaults.removePersistentDomain(forName: suite)
    }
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
}
