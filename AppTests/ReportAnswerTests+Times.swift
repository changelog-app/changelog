import Foundation
import Synchronization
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
    reports.saves([.kind: .bottle])
    reports.entryShows()
    reports.tapped(.saveFromDrawer)
    reports.entryShows()
    #expect(try await traces(fixture, reports) == [])
    reports.tapped(.saveFromRing)
    reports.saves([.kind: .bottle])
    reports.entryShows()
    #expect(try await traces(fixture, reports) == [.saveFromRing])
    #expect(fixture.sender.items.contains(.used(.ring)))
    let kinds = fixture.sender.items.compactMap {
      if case .timed(let timing) = $0 { timing.words[.kind] } else { nil }
    }
    #expect(kinds == [.bottle])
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

  /// No session in the background, and the next opening is the first.
  @Test func leftWhileItStartsIsNotOpened() async {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = fixture.launch()
    reports.answer(true)
    fixture.sender.holds = true
    let opening = Task { await reports.opened { [] } }
    while fixture.sender.starts.isEmpty { await Task.yield() }
    opening.cancel()
    reports.left()
    fixture.sender.holds = false
    #expect(await !opening.value)
    #expect(await reports.opened { [] })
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

  /// Looking at it begins with the finger, and ends without a result when the app leaves.
  @Test func onlyAScrollThatEndsIsTimed() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let reports = await opened(fixture)
    reports.scrolls()
    reports.scrolled(nil)
    reports.scrolls()
    reports.left()
    reports.scrolled(12)
    #expect(try await traces(fixture, reports) == [])
    reports.scrolls()
    reports.scrolled(12)
    #expect(try await traces(fixture, reports) == [.scroll])
  }

  #if DEBUG
    /// Some steps say themselves what went wrong, and return.
    @Test func aStepOfSharingThatFailsIsNotDone() async {
      let heard = Mutex<[ReportItem]>([])
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
      let flow = CaregiverFlow(
        account: account, client: SharingWire().client, directory: folder, project: "test",
        realJournal: Journal(url: folder.appending(path: "CareJournal/events.jsonl")),
        recoveryKey: { id, _, _ in id },
        prepareSharing: { _ in throw JournalError.verificationFailed })
      flow.startCreate()
      let ear: Report.Listener = { item, _ in heard.withLock { $0.append(item) } }
      await Report.$ear.withValue(ear) { await flow.submit(name: "Sample") }
      let sharing = heard.withLock { $0 }.filter {
        switch $0 {
        case .problem(.startSharing, _, _, _), .note(.sharing, _): true
        default: false
        }
      }
      #expect(
        sharing == [
          .problem(.startSharing, ReportCause(JournalError.verificationFailed), nil)
        ])
      #expect(flow.message != nil)
    }
  #endif
}
