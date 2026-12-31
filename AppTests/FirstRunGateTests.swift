import Foundation
import Testing

struct FirstRunGateTests {
  private func inTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try body(directory)
  }

  private func decide(in directory: URL, blocked: Bool = false) -> FirstRunGate.Decision {
    FirstRunGate.decide(
      blocked: blocked, state: FirstRunFile(directory: directory.appending(path: "FirstRun")).read,
      log: { FirstRunGate.log(in: directory) })
  }

  @Test func onlyAPhoneWithoutAnyLogStartsFresh() throws {
    try inTemporaryDirectory { directory in
      #expect(decide(in: directory) == .fresh)
      #expect(decide(in: directory, blocked: true) == .today)
    }
  }

  /// The second value is the journal's content. Nil: no file in the folder.
  @Test(arguments: [
    ("CareJournal", "{}\n"), ("CareJournal", ""), ("CareJournal", nil),
    ("CaregiverMembership", nil), ("MembershipPracticeJournal", nil),
  ])
  func anUpdateNeverShowsThePages(_ name: String, _ journal: String?) throws {
    try inTemporaryDirectory { directory in
      let folder = directory.appending(path: name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      if let journal {
        try Data(journal.utf8).write(to: folder.appending(path: "events.jsonl"))
      }
      #expect(decide(in: directory) == .markFinished)
    }
  }

  @Test func whatCannotBeReadIsDecidedLater() throws {
    try inTemporaryDirectory { directory in
      #expect(
        FirstRunGate.decide(blocked: false, state: { nil }, log: { .unreadable }) == .undecided)
      let state = directory.appending(path: "FirstRun")
      try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
      try Data("broken".utf8).write(to: state.appending(path: "state.json"))
      #expect(decide(in: directory) == .undecided)
    }
  }

  @Test func theOrderIsEraseWarningFinishedPage() throws {
    try inTemporaryDirectory { directory in
      let file = FirstRunFile(directory: directory.appending(path: "FirstRun"))
      let warning = FirstRunState.Warning(subject: .phone, wasOwner: true)
      try file.write(FirstRunState(page: .today, finished: true, warning: warning))
      #expect(decide(in: directory, blocked: true) == .today)
      #expect(decide(in: directory) == .warning(warning))
      try file.write(FirstRunState(page: .today, finished: true))
      #expect(decide(in: directory) == .today)
      try file.write(FirstRunState(page: .today))
      #expect(decide(in: directory) == .resume(FirstRunState(page: .today)))
    }
  }

  @Test(arguments: [FirstRunState.Page.begin, .bring])
  func anImportCutOffByTheEndOfTheAppContinuesAtTheUnits(_ page: FirstRunState.Page) {
    let decision = FirstRunGate.decide(
      blocked: false, state: { FirstRunState(page: page) }, log: { .entries })
    #expect(decision == .resume(FirstRunState(page: .units, keepsUnits: true)))
  }

  @Test func theFileHoldsNothingButProgress() throws {
    try inTemporaryDirectory { directory in
      let file = FirstRunFile(directory: directory)
      try file.write(
        FirstRunState(page: .units, result: .joined, warning: .init(subject: .account)))
      let data = try Data(contentsOf: directory.appending(path: "state.json"))
      let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      #expect(Set(json.keys) == ["page", "result", "keepsUnits", "finished", "signsOut", "warning"])
    }
  }
}
