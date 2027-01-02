import Foundation
import Testing

@testable import Core

/// The question, the answer and the days that wait, with a sender that only counts.
@MainActor
struct ReportAnswerTests {
  @MainActor
  private final class Sender: ReportSender {
    var starts: [ReportFiles.Consent] = []
    var sent: [ReportDay] = []
    var stops = 0
    func start(_ consent: ReportFiles.Consent, logSize: ReportDay.LogSize) async {
      starts.append(consent)
    }
    func send(_ days: [ReportDay]) { sent += days }
    func stop() { stops += 1 }
  }

  @MainActor
  private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sender = Sender()
    var hasAddress = true
    var now = Date(timeIntervalSince1970: 1_780_000_000)
    var version = ReportDay.Version(app: "1", system: "27.1")
    var folder: URL { root.appending(path: "Reports") }
    var cache: URL { root.appending(path: "Cache") }

    /// A launch: everything known comes from the iPhone.
    func launch() -> AppReports {
      AppReports(
        phone: .init(
          sender: hasAddress ? sender : nil, files: ReportFiles(directory: folder),
          traces: [cache], version: version, now: { self.now }, pause: .zero))
    }

    func useEverything(_ reports: AppReports) async {
      for feature in ReportDay.Feature.allCases { reports.use(feature) }
      for speed in ReportDay.Speed.allCases {
        reports.begin(speed)
        reports.end(speed)
      }
      reports.entryShows()
      await reports.opened { (4000, [.sharing]) }
      reports.saved()
    }

    var isUntouched: Bool {
      !FileManager.default.fileExists(atPath: root.path) && sender.starts.isEmpty
        && sender.sent.isEmpty
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
  }

  @Test func withoutAYesNothingHappens() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    #expect(reports.asks)
    await fixture.useEverything(reports)
    fixture.now += 3 * 86_400
    await fixture.useEverything(fixture.launch())
    #expect(fixture.isUntouched)
  }

  /// Never over a running feed, an open sheet or an unfinished action, and not before the log is there.
  @Test func onlyAQuietMomentIsForAQuestion() {
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let start = CareEvent(date: now, kind: .nursingStart(side: .left))
    let stop = CareEvent(date: now + 600, kind: .nursingStop(startID: start.id))
    let (running, over) = (Summary(events: [start]), Summary(events: [start, stop]))
    #expect(AppReports.isQuiet(over, isBusy: false, hasSheet: false))
    #expect(!AppReports.isQuiet(running, isBusy: false, hasSheet: false))
    #expect(!AppReports.isQuiet(over, isBusy: true, hasSheet: false))
    #expect(!AppReports.isQuiet(over, isBusy: false, hasSheet: true))
    #expect(!AppReports.isQuiet(nil, isBusy: false, hasSheet: false))
  }

  /// Opened long after a start in the background: no wait. A process that iOS started slowly: one.
  @Test func aSlowLaunchCountsAndABackgroundStartDoesNot() {
    AppReports.launched()
    AppReports.launch = .now - .seconds(10)
    AppReports.checkLaunch(at: .now + .seconds(4))
    #expect(AppReports.launch != nil)
    AppReports.checkLaunch(at: .now + .seconds(6))
    #expect(AppReports.launch == nil)
  }

  /// No address in the build: no question, no switch, and an answer changes nothing.
  @Test func withoutAnAddressNothingHappens() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.hasAddress = false
    let reports = fixture.launch()
    #expect(!reports.isAvailable && !reports.asks)
    reports.answer(true)
    await fixture.useEverything(reports)
    try reports.erase()
    #expect(reports.answer == nil)
    #expect(fixture.isUntouched)
  }

  @Test func aNoIsAskedOnceAndLeavesNothingBehind() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(false)
    let again = fixture.launch()
    #expect(!again.asks)
    #expect(again.answer == .declined)
    await fixture.useEverything(again)
    let left = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    #expect(left == ["ReportsDeclined"])
    #expect(fixture.sender.starts.isEmpty)
  }

  /// A widget can start the app after a restart, before the iPhone was unlocked: files can be seen but not read.
  @Test(arguments: [true, false])
  func beforeTheFirstUnlockAnAnswerIsNotForgotten(_ share: Bool) throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(share)
    let file = fixture.root.appending(path: share ? "Reports/consent.json" : "ReportsDeclined")
    let lock = { (rights: Int) in
      try FileManager.default.setAttributes([.posixPermissions: rights], ofItemAtPath: file.path)
    }
    try lock(0)
    let reports = fixture.launch()
    #expect(!reports.asks)
    try lock(0o600)
    #expect(!reports.asks)
    #expect(reports.answer == (share ? .agreed : .declined))
  }

  /// The numbers of the old app stay its own, and nothing counts twice that day.
  @Test func anUpdateStartsANewRecord() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let old = fixture.launch()
    old.answer(true)
    old.use(.siri)
    old.add(.firstScreen, 2000)
    old.saved()
    fixture.version = .init(app: "2", system: "27.1")
    let new = fixture.launch()
    for feature in [ReportDay.Feature.siri, .plus] { new.use(feature) }
    new.add(.firstScreen, 500)
    fixture.now += 86_400
    await new.opened { (10, []) }
    let sent = fixture.sender.sent
    #expect(sent.map(\.version.app) == ["1", "2"])
    #expect(sent.map(\.features) == [[.siri], [.plus]])
    #expect(sent.flatMap(\.summary).map(\.slowest) == [2000, 500])
    #expect(sent.allSatisfy { $0.logSize == nil }, "The log wasn't open that day")
  }

  @Test func aYesSendsEachDayOnceAndOnlyWhenItIsOver() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    await fixture.useEverything(reports)
    await fixture.useEverything(reports)
    #expect(fixture.sender.starts.count == 1)
    #expect(fixture.sender.sent.isEmpty, "Today isn't over")

    fixture.now += 86_400
    let next = fixture.launch()
    #expect(!next.asks)
    await next.opened { (10, []) }
    await next.opened { (10, []) }
    let day = try #require(fixture.sender.sent.first)
    #expect(fixture.sender.sent.count == 1)
    #expect(day.features == Set(ReportDay.Feature.allCases))
    #expect(day.logSize == .more)
    #expect(Set(fixture.sender.starts.map(\.id)).count == 1)
    next.saved()
    await fixture.launch().opened { (10, []) }
    #expect(fixture.sender.sent.count == 1)
  }

  @Test(arguments: [false, true])
  func switchingOffAndErasingDeleteWhatWaitsAndTheID(erases: Bool) async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    await fixture.useEverything(reports)
    let first = try #require(fixture.sender.starts.first?.id)
    if erases { try reports.erase() } else { reports.answer(false) }
    #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    #expect(fixture.sender.stops >= 2)
    await fixture.useEverything(reports)
    #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    #expect(fixture.launch().asks == erases, "Only an erased iPhone asks again")

    reports.answer(true)
    fixture.now += 86_400
    await reports.opened { (0, []) }
    #expect(fixture.sender.sent.isEmpty, "Nothing from before comes back")
    #expect(fixture.sender.starts.last?.id != first)
  }

  /// An earlier build had an address, this one has none. Or the app ended while it was still deleting.
  @Test(arguments: [false, true])
  func leftoversGo(hasAddress: Bool) throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(!hasAddress)
    try FileManager.default.createDirectory(at: fixture.cache, withIntermediateDirectories: true)
    fixture.hasAddress = hasAddress
    let reports = fixture.launch()
    if hasAddress { reports.read() } else { try reports.erase() }
    reports.saved()
    #expect(!FileManager.default.fileExists(atPath: fixture.cache.path))
    #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
  }

  @Test func switchedOffWhileItStartsItStopsAgain() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    async let opened: Void = reports.opened { (0, []) }
    reports.answer(false)
    await opened
    await fixture.useEverything(reports)
    #expect(fixture.sender.starts.count <= 1)
    #expect(fixture.sender.sent.isEmpty)
    #expect(fixture.sender.stops > fixture.sender.starts.count)
  }

  @Test func theYesIsInNoBackup() throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(true)
    let values = try fixture.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test func theWayToLogCountsOnceTheEntryShows() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    reports.entryShows()
    reports.begin(.ringSave)
    reports.dropAll()
    reports.entryShows()
    // That entry never showed.
    reports.begin(.ringSave)
    reports.begin(.drawerSave)
    reports.entryShows()
    reports.saved()
    fixture.now += 86_400
    await reports.opened { (0, []) }
    #expect(fixture.sender.sent.first?.features == [.drawer])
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
}
