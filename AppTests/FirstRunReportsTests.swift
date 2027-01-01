import Foundation
import Testing

@testable import Core

/// The introduction's last page, where a build can send reports and nobody has answered yet.
@MainActor
struct FirstRunReportsTests {
  @MainActor
  private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = UUID().uuidString
    let defaults: UserDefaults
    var asks = true
    var file: FirstRunFile { FirstRunFile(directory: root) }

    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

    func launch() -> FirstRunProgress {
      let progress = FirstRunProgress(
        phone: .init(
          file: file, blocked: { false }, log: { .absent }, usUnits: { false }, defaults: defaults,
          forgetSession: {}, asksReports: { self.asks }))
      progress.decide()
      return progress
    }

    func clean() {
      try? FileManager.default.removeItem(at: root)
      defaults.removePersistentDomain(forName: suite)
    }
  }

  /// After everything about the log, as a page of its own. Its answer opens Today.
  @Test(arguments: [false, true])
  func theQuestionIsTheLastPage(knowsDetails: Bool) throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    var progress = fixture.launch()
    progress.skip()
    progress.next()
    progress.hasBirthDetails = knowsDetails
    #expect(progress.page == .units)
    #expect(!progress.isLast)
    progress.next()
    if !knowsDetails {
      #expect(progress.page == .details)
      #expect(progress.position == 7)
      #expect(!progress.isLast, "“Open Today” would be wrong here")
      progress.skip()
    }
    #expect(progress.page == .reports)
    #expect(progress.segments == (knowsDetails ? 7 : 8))
    #expect(progress.position == progress.segments)
    progress.back()
    #expect(progress.page == (knowsDetails ? .units : .details))
    progress.next()

    progress = fixture.launch()
    #expect(progress.page == .reports, "Nobody answered before the restart")
    // Answered: the page stays complete until it has slid away.
    fixture.asks = false
    #expect(progress.position == progress.segments)
    progress.next()
    #expect(!progress.isShown)
    #expect(try fixture.file.read() == FirstRunState(finished: true))
  }

  /// An update took the address away, or the answer was saved and the end of the introduction wasn't.
  @Test func aQuestionThatIsNoLongerOpenOpensToday() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    fixture.asks = false
    try fixture.file.write(FirstRunState(page: .reports))
    #expect(!fixture.launch().isShown)
    #expect(try fixture.file.read() == FirstRunState(finished: true))
  }
}
