import Foundation
import Testing

@testable import Core

/// The question, the answer and what goes out after it, with a sender that only notes.
@MainActor
struct ReportAnswerTests {
  final class Sender: ReportSender, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(said: ReportSaid, times: Int)] = []
    @MainActor var starts: [ReportFiles.Consent] = []
    @MainActor var stops = 0
    /// A start that isn't done yet.
    @MainActor var holds = false
    var sent: [(said: ReportSaid, times: Int)] { lock.withLock { all } }
    var items: [ReportItem] { sent.map(\.said.item) }

    @MainActor func start(_ consent: ReportFiles.Consent) async {
      starts.append(consent)
      while holds { await Task.yield() }
    }
    func send(_ said: ReportSaid, times: Int) { lock.withLock { all.append((said, times)) } }
    func screen(_ isOpen: Bool) {}
    @MainActor func stop() { stops += 1 }
  }

  @MainActor
  final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sender = Sender()
    var hasAddress = true
    var now = Date(timeIntervalSince1970: 1_780_000_000)
    var folder: URL { root.appending(path: "Reports") }
    var cache: URL { root.appending(path: "Cache") }

    /// A launch: everything known comes from the iPhone.
    func launch() -> AppReports {
      AppReports(
        phone: .init(
          sender: hasAddress ? sender : nil, files: ReportFiles(directory: folder),
          traces: [cache], now: { self.now }, pause: .zero))
    }

    func useEverything(_ reports: AppReports) async {
      for feature in ReportFeature.allCases { reports.use(feature) }
      for trace in ReportTrace.allCases {
        reports.begin(trace)
        reports.end(trace)
      }
      reports.entryShows()
      reports.outbox.add(.problem(.saveKey, ReportCause(keychain: -34018), nil), now)
      await reports.opened { [.sharing] }
      reports.outbox.settle()
    }

    var isUntouched: Bool {
      !FileManager.default.fileExists(atPath: root.path) && sender.starts.isEmpty
        && sender.sent.isEmpty
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
  }

  @Test func withoutAYesNothingHappens() async {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    await fixture.useEverything(reports)
    #expect(reports.asks)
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
    #expect(fixture.sender.starts.isEmpty && fixture.sender.sent.isEmpty)
  }

  /// A yes from before reports were live, with its days and what Sentry kept.
  @Test func anOlderYesAsksAgainAndLeavesNothing() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    for folder in [fixture.folder, fixture.cache] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data(#"{"id":"5E1F0000-AAAA-4BBB-8CCC-0123456789AB","since":1}"#.utf8)
      .write(to: fixture.folder.appending(path: "consent.json"))
    try Data("[]".utf8).write(to: fixture.folder.appending(path: "days.json"))
    let reports = fixture.launch()
    await fixture.useEverything(reports)
    #expect(reports.asks)
    #expect(fixture.sender.starts.isEmpty && fixture.sender.sent.isEmpty)
    // An answer waits until the old files are gone.
    reports.answer(true)
    let left = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)
    #expect(left == ["consent.json"])
    #expect(!FileManager.default.fileExists(atPath: fixture.cache.path))
    #expect(!fixture.launch().asks)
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

  // MARK: After a yes

  /// Also what happened before Sentry ran, like a Keychain that refuses while the app starts.
  @Test func aYesSendsAtOnceWithTheRealTime() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(true)
    let reports = fixture.launch()
    let early = fixture.now
    reports.outbox.add(.problem(.readKey, ReportCause(keychain: -34018), nil), early)
    fixture.now += 2
    await reports.opened { [.estimate] }
    fixture.now += 60
    reports.use(.trends)
    reports.outbox.settle()
    let sent = fixture.sender.sent
    #expect(sent.first?.said.item == .problem(.readKey, ReportCause(keychain: -34018), nil))
    #expect(sent.map(\.said.time) == [early, early + 2, early + 2, early + 62])
    #expect(Array(fixture.sender.items.suffix(2)) == [.used(.estimate), .used(.trends)])
    guard case .note(.opened, let fields)? = fixture.sender.items.dropFirst().first else {
      Issue.record("Nobody knows that it was opened")
      return
    }
    #expect(fields[.start] == .cold && fields[.lastOpened] == .never)
    await reports.opened { [] }
    #expect(fixture.sender.starts.count == 1)
  }

  @Test(arguments: [false, true])
  func switchingOffAndErasingDeleteWhatWaitsAndTheID(erases: Bool) async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    await fixture.useEverything(reports)
    let first = try #require(fixture.sender.starts.first?.id)
    let sent = fixture.sender.sent.count
    #expect(sent > 0)
    if erases { try reports.erase() } else { reports.answer(false) }
    #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    #expect(fixture.sender.stops >= 2)
    await fixture.useEverything(reports)
    // The pictures that end its times come later.
    try await Task.sleep(for: .milliseconds(200))
    #expect(fixture.sender.sent.count == sent)
    #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    // Not with another launch: its cleaning up would race with the next yes.
    let isDeclined = try ReportFiles(directory: fixture.folder).isDeclined()
    #expect(isDeclined != erases, "Only an erased iPhone asks again")

    reports.answer(true)
    await reports.opened { [] }
    reports.outbox.settle()
    #expect(fixture.sender.sent.count == sent + 1, "Only that it was opened")
    #expect(fixture.sender.starts.last?.id != first)
  }

  @Test func switchedOffWhileItStartsItStopsAgain() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    fixture.sender.holds = true
    let opened = Task { await reports.opened { [] } }
    while fixture.sender.starts.isEmpty { await Task.yield() }
    reports.answer(false)
    let stops = fixture.sender.stops
    fixture.sender.holds = false
    #expect(await !opened.value)
    #expect(fixture.sender.stops == stops + 1, "What came up in between")
    await fixture.useEverything(reports)
    #expect(fixture.sender.starts.count == 1)
    #expect(fixture.sender.sent.isEmpty)
  }

  @Test func theYesIsInNoBackup() throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    fixture.launch().answer(true)
    let values = try fixture.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  /// A loop is one report with its count. No network is none.
  @Test func repeatsAndOutagesAreNotedButNoReports() async {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    await reports.opened { [] }
    let broken = ReportItem.problem(.saveKey, ReportCause(keychain: -34018), nil)
    for _ in 0..<5 { reports.outbox.add(broken, fixture.now) }
    reports.outbox.add(
      .problem(.askServer, ReportCause(SyncFailure.offline), .uploads), fixture.now)
    reports.outbox.settle()
    #expect(fixture.sender.sent.dropFirst().map(\.times) == [1, 0, 0, 0, 0, 0])
  }
}
