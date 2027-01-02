import Foundation
import Testing

@testable import Core

/// What reports can say, before any of it reaches Sentry.
struct ReportTests {
  @Test(arguments: [
    (ReportSize.bytes, 0, 0), (.bytes, 96, 96), (.bytes, 1_449, 1_400), (.bytes, 123_456, 120_000),
    (.bytesSent, 4_460, 4_500), (.bytesReceived, 99_900, 100_000), (.lines, 1, 10),
    (.lines, 14, 10),
    (.entries, 995, 1000), (.entries, 1_234, 1_200), (.days, 7, 7), (.uncoveredMilliseconds, 7, 7),
    (.uncoveredMilliseconds, 1_234, 1_200),
  ])
  func sizesAreRough(_ size: ReportSize, _ value: Int, _ said: Int) {
    #expect(size.rounded(value) == said)
    #expect(size.rounded(said) == said, "The filter can't tell it from a rough one")
  }

  @Test func onlyAListedCauseIsSaid() {
    let cause = { (error: any Error) in ReportCause(error).text }
    #expect(cause(JournalError.verificationFailed) == "JournalError verificationFailed")
    #expect(
      cause(JournalError.invalidCorrection(.overlapsPump))
        == "JournalError invalidCorrection, CorrectionError overlapsPump")
    #expect(cause(HuckleberryError.malformed(line: 412)) == "HuckleberryError malformed")
    struct Stray: Error { let note = "woke up twice" }
    #expect(ReportCause(Stray()).text == "other")
    #expect(ReportCause(NSError(domain: "Testname", code: 7)).text == "other")
    #expect(ReportCause(keychain: -34018).text == "NSOSStatusErrorDomain -34018")
    #expect(
      ReportCause(SyncFailure.unavailable, status: 503).text == "SyncFailure unavailable, HTTP 503")
  }

  #if canImport(ObjectiveC)
    /// A full disk shows only in what the error holds.
    @Test func aCauseSaysWhatIsBehindIt() {
      let full = NSError(domain: NSPOSIXErrorDomain, code: 28, userInfo: ["NSFilePath": "/var/log"])
      let error = NSError(
        domain: NSCocoaErrorDomain, code: 640,
        userInfo: [NSUnderlyingErrorKey: full, NSLocalizedDescriptionKey: "woke up twice"])
      let cause = ReportCause(error)
      #expect(cause.text == "NSCocoaErrorDomain 640, NSPOSIXErrorDomain 28")
      #expect(ReportCause.isKnown(cause.text))
    }
  #endif

  /// A kind and what was done, whatever the entry says.
  @Test func anEntryIsItsKind() {
    let id = UUID()
    let note = Entry.note(date: .now, text: "woke up twice")
    let words: [(CareEvent.Kind, [ReportField: ReportWord])] = [
      (.bottle(amount: Volume(value: 120, unit: .milliliters)), [.kind: .bottle, .change: .added]),
      (.nursingStart(side: .left), [.kind: .nursing, .change: .started]),
      (.nursingSwitch(startID: id, side: .right), [.kind: .nursing, .change: .switched]),
      (.nursingStop(startID: id), [.kind: .nursing, .change: .stopped]),
      (.correction(entryID: id, replacement: note), [.kind: .note, .change: .edited]),
      (.correction(entryID: id, replacement: nil), [.change: .removed]),
    ]
    for (kind, said) in words { #expect(CareEvent(date: .now, kind: kind).words == said) }
  }

  @Test(arguments: [
    ("NSOSStatusErrorDomain -34018", true), ("SyncFailure unavailable, HTTP 503", true),
    ("other", true), ("JournalError other, other", true), ("other 7", false),
    ("NSCocoaErrorDomain woke", false), ("JournalError woke up twice", false),
    ("JournalError Testname", false), ("Testname 1", false), ("HTTP 5033", false), ("", false),
    ("NSCocoaErrorDomain 123456789012", false),
  ])
  func aCauseIsCheckedAgain(_ text: String, _ passes: Bool) {
    #expect(ReportCause.isKnown(text) == passes)
  }

  @Test func noNetworkIsNoProblem() {
    #expect(ReportCause(SyncFailure.offline).isEveryday)
    #expect(ReportCause(URLError(.notConnectedToInternet)).isEveryday)
    #expect(ReportCause(keychain: -25308).isEveryday)
    #expect(!ReportCause(keychain: -34018).isEveryday)
    #expect(!ReportCause(URLError(.timedOut)).isEveryday)
  }

  @Test func aLoopOfTheSameFailureIsThreeReportsADay() throws {
    var limits = ReportLimits()
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let sent = (0..<100).map { limits.take("save key", at: now + Double($0)) }
    #expect(sent == [1] + Array(repeating: nil, count: 99))
    // Each launch brings it again.
    limits = try JSONDecoder().decode(ReportLimits.self, from: JSONEncoder().encode(limits))
    let later = [700, 1_400, 2_100, 86_400].map { limits.take("save key", at: now + $0) }
    #expect(later == [100, 1, nil, 1], "With how often it happened")
  }

  @Test func manyFailuresAreTwentyADay() {
    var limits = ReportLimits()
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let sent = (0..<50).compactMap { limits.take("problem \($0)", at: now) }
    #expect(sent.count == ReportLimits.allADay)
  }

  @Test func whatIsSmallGoesOutAtAPace() {
    var pace = ReportPace(aMinute: 3, anHour: 5)
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    let taken = [0, 1, 2, 3, 61, 62, 63, 3_700].filter { pace.take("sync", at: now + Double($0)) }
    #expect(taken == [0, 1, 2, 61, 62, 3_700])
    let other = pace.take("scroll", at: now)
    #expect(other, "Each name has its own")
  }

  // MARK: The answer

  private func files() -> ReportFiles {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    return ReportFiles(directory: root.appending(path: "Reports"))
  }

  /// It was given to a question that promised less.
  @Test func aYesToAnOlderQuestionIsNone() throws {
    let files = files()
    defer { try? files.erase() }
    try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
    try Data(#"{"id":"5E1F0000-AAAA-4BBB-8CCC-0123456789AB","since":1}"#.utf8)
      .write(to: files.directory.appending(path: "consent.json"))
    #expect(try files.consent() == nil)
    let consent = ReportFiles.Consent(since: .now)
    try files.agree(consent)
    #expect(try files.consent()?.id == consent.id)
  }

  @Test func whatIsKeptNeedsAYesAndEndsWithIt() throws {
    let files = files()
    defer { try? files.erase() }
    var memory = ReportFiles.Memory()
    memory.opened = Date(timeIntervalSince1970: 1_780_000_000)
    try files.save(memory)
    #expect(!FileManager.default.fileExists(atPath: files.directory.path))
    try files.agree(.init(since: .now))
    try files.save(memory)
    #expect(files.memory() == memory)
    try files.decline()
    #expect(files.memory() == .init())
    #expect(!FileManager.default.fileExists(atPath: files.directory.path))
  }
}

/// One listener and one place in front for the whole app, so these run one after the other. Other suites use journals
/// meanwhile, and their steps count for what is in front here. Only steps that nobody else has are looked at then.
@Suite(.serialized)
struct StepTimesTests {
  private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [ReportItem] = []
    var items: [ReportItem] { lock.withLock { all } }
    func add(_ item: ReportItem) { lock.withLock { all.append(item) } }
  }

  private func wait(_ milliseconds: UInt32) { usleep(milliseconds * 1000) }

  /// On a thread of its own. A task would wait for the other suites, whose steps fill the list meanwhile.
  private func elsewhere(_ work: @escaping @Sendable () -> Void) {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      work()
      done.signal()
    }
    done.wait()
  }

  @Test func stepsHoldStepsAndAGapShows() throws {
    let heard = Heard()
    Report.listen { item, _ in heard.add(item) }
    defer { Report.listen(nil) }
    let value = Report.whole(.updateWidgets) {
      Report.timed(.buildWidgetData) {
        Report.timed(.readJournal) { Report.size(.bytes, 700) }
        Report.size(.entries, 12)
      }
      wait(30)
      return 7
    }
    #expect(value == 7)
    let begun = heard.items.compactMap {
      if case .began(let id, .updateWidgets) = $0 { id } else { nil }
    }
    let timings = heard.items.compactMap { if case .timed(let timing) = $0 { timing } else { nil } }
    let timing = try #require(timings.first { $0.trace == .updateWidgets })
    #expect(begun == [timing.id])
    #expect(timing.steps.map(\.name) == [.buildWidgetData, .readJournal])
    #expect(timing.steps.map(\.parent) == [nil, 0])
    #expect(timing.steps.map(\.sizes) == [[.entries: 12], [.bytes: 700]])
    #expect(timing.uncovered >= 25, "Nobody knows what took these")
  }

  /// A save's steps run on the journal's actor, in a task that knows nothing of the tap.
  @Test func stepsOfOtherTasksCountForWhatIsInFront() async throws {
    let times = StepTimes(.saveFromRing)
    times.comeToFront()
    Report.goes()
    elsewhere { Report.timed(.prepareDrawer) { _ = usleep(5_000) } }
    // A pass has its own whole and stays out.
    let heard = Heard()
    Report.listen { item, _ in heard.add(item) }
    await Report.whole(.sync) { await Report.timed(.groupTrends) { await Task.yield() } }
    Report.listen(nil)
    Report.isBack()
    times.leaveFront()
    Report.timed(.groupDays) {}
    let own: [ReportStep] = [
      .waitForJournal, .prepareDrawer, .groupTrends, .waitForMain, .groupDays,
    ]
    let names = times.result().steps.map(\.name).filter(own.contains)
    #expect(names == [.waitForJournal, .prepareDrawer, .waitForMain])
  }

  /// "update screens" was noted from outside, and what the screens did meanwhile belongs in it.
  @Test func aStepAroundOthersHoldsThem() {
    let times = StepTimes(.openTrends)
    let start = ContinuousClock.now
    StepTimes.$place.withValue(.init(times: times, step: nil)) {
      Report.timed(.groupTrends) { wait(4) }
    }
    times.add(.updateScreens, from: start)
    let steps = times.result().nested().steps
    #expect(steps.map(\.name) == [.groupTrends, .updateScreens])
    #expect(steps.map(\.parent) == [1, nil])
  }

  @Test func withoutAListenerNothingIsTimed() {
    #expect(Report.whole(.sync) { Report.isTiming } == false)
    #expect(Report.timed(.readJournal) { 3 } == 3)
  }

  /// As a whole save does it, with the names the trace has at Sentry.
  @Test func aSaveNamesEachOfItsSteps() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let journal = Journal(url: root.appending(path: "events.jsonl"))
    let times = StepTimes(.saveFromDrawer)
    try await StepTimes.$place.withValue(.init(times: times, step: nil)) {
      _ = try await journal.append(CareEvent(date: .now, kind: .diaper(.wet)))
    }
    let names = Set(times.result().steps.map(\.name))
    #expect(
      names.isSuperset(of: [
        .prepareJournal, .readJournal, .decodeJournal, .checkEntry, .writeEntry, .readBack,
      ]))
  }
}
