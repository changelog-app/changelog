import Foundation
import Testing

@testable import Core

/// What is timed, and what isn't.
extension ReportAnswerTests {
  private func traces(_ fixture: Fixture, _ reports: AppReports) async throws -> [ReportTrace] {
    // The next picture ends one.
    try await Task.sleep(for: .milliseconds(200))
    reports.outbox.settle()
    return fixture.sender.items.compactMap {
      if case .timed(let timing) = $0 { timing.trace } else { nil }
    }
  }

  private func opened(_ fixture: Fixture) async -> AppReports {
    let reports = fixture.launch()
    reports.answer(true)
    await reports.opened { [] }
    return reports
  }

  @Test func onlyATapThatSavesIsTimed() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = await opened(fixture)
    // An edit without such a tap, and a button that saved nothing.
    reports.saves()
    reports.entryShows()
    reports.tapped(.saveFromDrawer)
    reports.entryShows()
    #expect(try await traces(fixture, reports) == [])
    reports.tapped(.saveFromRing)
    reports.saves()
    reports.entryShows()
    #expect(try await traces(fixture, reports) == [.saveFromRing])
    #expect(fixture.sender.items.contains(.used(.ring)))
    #expect(!fixture.sender.items.contains(.used(.drawer)))
  }

  @Test func leavingTheAppEndsNoTimes() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = await opened(fixture)
    reports.comesToScreen(isLate: false)
    reports.begin(.openDrawer)
    reports.begin(.openTrends)
    reports.left()
    reports.end(.openDrawer)
    reports.end(.openTrends)
    #expect(try await traces(fixture, reports) == [])
    reports.comesToScreen(isLate: false)
    reports.end(.comeBack)
    #expect(try await traces(fixture, reports) == [.comeBack])
  }

  /// Opened long after a start in the background: no wait. A process that iOS started slowly: one.
  @Test(arguments: [(false, [ReportTrace.openApp]), (true, [])])
  func aSlowLaunchCountsAndABackgroundStartDoesNot(
    _ isLate: Bool, _ timed: [ReportTrace]
  ) async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(true)
    let reports = fixture.launch()
    reports.begin(.openApp, at: .now - .seconds(3))
    // No screen yet: that is no leaving.
    reports.left()
    reports.comesToScreen(isLate: isLate)
    reports.end(.openApp)
    await reports.opened { [] }
    #expect(try await traces(fixture, reports) == timed)
  }

  @Test(arguments: [
    ("https://0123456789abcdef0123456789abcdef@o1.ingest.us.sentry.io/2", true),
    ("", false), ("$(CHANGELOG_SENTRY_DSN)", false),
    ("http://0123456789abcdef0123456789abcdef@o1.ingest.us.sentry.io/2", false),
    ("https://0123456789abcdef0123456789abcdef@o1.ingest.example.com/2", false),
    ("https://0123456789abcdef0123456789abcdef:secret@o1.ingest.us.sentry.io/2", false),
  ])
  func onlyAnAddressOfSentryCounts(_ address: String, counts: Bool) {
    #expect((AppReports.address(in: ["ChangelogReportsAddress": address]) != nil) == counts)
  }

  /// A running timer isn't uploaded. "Saved" without an upload, or a pass and a widget without "saved", would say so.
  @Test func aStartedTimerLooksLikeAClosedDrawer() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = await opened(fixture)
    reports.outbox.settle()
    let before = fixture.sender.items.count
    func timed(_ trace: ReportTrace) -> ReportItem {
      .timed(
        ReportTiming(
          id: UUID(), trace: trace, start: fixture.now, seconds: 0.2, steps: [], sizes: [:],
          words: [:]))
    }
    func save(_ hushes: Bool) {
      for item: ReportItem in [.note(.drawerOpened, [:])] + (hushes ? [.hush] : []) + [
        timed(.updateWidgets), .note(.saved, [:]), .used(.drawer), timed(.saveFromDrawer),
        .note(.drawerClosed, [:]), .note(.syncStarted, [:]),
      ] { reports.outbox.add(item, fixture.now) }
      fixture.now += 11
      reports.outbox.add(.note(.syncEnded, [.result: .done]), fixture.now)
      reports.outbox.settle()
    }
    save(true)
    #expect(
      Array(fixture.sender.items.dropFirst(before)) == [
        .note(.drawerOpened, [:]), .note(.drawerClosed, [:]),
      ])
    let after = fixture.sender.items.count
    save(false)
    #expect(fixture.sender.items.count == after + 8)
  }

  /// Only measurements are added on Trends.
  @Test func aDrawerOnTrendsGoesUnmentioned() async {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = await opened(fixture)
    reports.outbox.settle()
    let before = fixture.sender.items.count
    let page = { (page: ReportWord) in ReportItem.note(.page, [.page: page]) }
    let drawer: [ReportItem] = [
      .used(.plus), .note(.drawerOpened, [:]), .note(.notSaved, [:]), .note(.drawerClosed, [:]),
    ]
    for item in [page(.trends)] + drawer + [page(.today)] + drawer {
      reports.outbox.add(item, fixture.now)
    }
    reports.outbox.settle()
    #expect(
      Array(fixture.sender.items.dropFirst(before)) == [page(.trends), page(.today)] + drawer)
  }

  /// From the tap to the screen, through the store that the buttons use.
  @Test func everySaveOfTheStoreLooksTheSame() async throws {
    var looks: [String: [String]] = [:]
    let now = Date(timeIntervalSinceNow: -600)
    let saves: [(String, @MainActor (QuickLogStore) async -> Bool)] = [
      ("diaper", { await $0.save(.diaper(.wet), at: now) }),
      ("bottle", { await $0.save(.bottle(amount: nil), at: now) }),
      ("note", { await $0.save(.note("woke up twice"), at: now) }),
      ("pump", { await $0.save(.pump(amount: nil, duration: 900), at: now) }),
      ("past feed", { await $0.savePastFeed(side: .left, duration: 600, endingAt: now) }),
    ]
    for (kind, save) in saves {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let store = QuickLogStore(
        journal: Journal(url: root.appending(path: "events.jsonl")), publisher: .discarding)
      await store.refresh()
      let times = StepTimes(.saveFromDrawer)
      let isSaved = await StepTimes.$place.withValue(.init(times: times, step: nil)) {
        await save(store)
      }
      #expect(isSaved, "\(kind)")
      // How long the main thread was busy is luck.
      looks[kind] = times.result().steps.filter { $0.name != .waitForMain }
        .map { "\($0.name.rawValue) \($0.isMain)" }
    }
    let plain = try #require(looks["diaper"])
    #expect(plain.contains("write entry false"))
    for (kind, look) in looks { #expect(look == plain, "\(kind)") }
  }
}
