import Foundation
import Testing

@testable import Core

@MainActor
struct FirstRunFlowTests {
  @MainActor
  private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = UUID().uuidString
    let defaults: UserDefaults
    var file: FirstRunFile { FirstRunFile(directory: root.appending(path: "FirstRun")) }
    var blocked = false
    var log = FirstRunGate.Log.absent
    var usUnits = false
    var sessionsForgotten = 0
    var keychainFails = false

    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }

    /// A launch: everything known comes from the file.
    func launch() -> FirstRunProgress {
      let progress = FirstRunProgress(
        phone: .init(
          file: file, blocked: { self.blocked }, log: { self.log }, usUnits: { self.usUnits },
          defaults: defaults,
          forgetSession: {
            if self.keychainFails { throw CocoaError(.fileReadNoPermission) }
            self.sessionsForgotten += 1
          }))
      progress.decide()
      return progress
    }

    var units: [String?] {
      ["bottleVolumeUnit", "growthUnits"].map { defaults.string(forKey: $0) }
    }

    func clean() {
      try? FileManager.default.removeItem(at: root)
      defaults.removePersistentDomain(forName: suite)
    }
  }

  @Test(arguments: [true, false])
  func aNewPhoneStartsSignedOutWithTheUnitsOfItsRegion(inUS: Bool) throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    fixture.usUnits = inUS
    let progress = fixture.launch()
    #expect(progress.page == .welcome)
    #expect(fixture.sessionsForgotten == 1)
    #expect(fixture.units == (inUS ? ["fluidOunces", "imperial"] : ["milliliters", "metric"]))
    // Only once: signing in on page 1 must survive a restart.
    #expect(fixture.launch().page == .welcome)
    #expect(fixture.sessionsForgotten == 1)
  }

  @Test func anUpdateChangesNothing() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    fixture.log = .entries
    fixture.usUnits = true
    #expect(!fixture.launch().isShown)
    #expect(fixture.units == [nil, nil])
    #expect(fixture.sessionsForgotten == 0)
    #expect(try fixture.file.read() == FirstRunState(finished: true))
  }

  @Test func aLockedKeychainPostponesTheStart() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    fixture.keychainFails = true
    #expect(!fixture.launch().isShown)
    #expect(try fixture.file.read() == nil)
    fixture.keychainFails = false
    #expect(fixture.launch().page == .welcome)
  }

  @Test func everyPageComesBackAfterARelaunch() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    var progress = fixture.launch()
    var seen: [FirstRunState.Page] = []
    while let page = progress.page {
      seen.append(page)
      if page == .units {
        fixture.defaults.set("fluidOunces", forKey: "bottleVolumeUnit")
      }
      progress = fixture.launch()
      #expect(progress.page == page)
      progress.next()
    }
    #expect(seen == [.welcome, .practice, .today, .widgets, .begin, .units, .details])
    #expect(fixture.units == ["fluidOunces", "metric"])
    fixture.log = .empty
    #expect(!fixture.launch().isShown)
  }

  @Test(arguments: [FirstRunState.Page.joined, .imported, .restored])
  func aLogThatArrivedLeadsToTheUnitsAndBackToItsResult(_ result: FirstRunState.Page) throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    var progress = fixture.launch()
    progress.skip()
    #expect(progress.page == .begin)
    if result != .joined {
      progress.bring()
      progress.back()
      #expect(progress.page == .begin)
      progress.bring()
    }
    progress.completed(result)
    fixture.log = .entries
    progress = fixture.launch()
    #expect(progress.page == result)
    progress.back()
    #expect(progress.page == result, "A finished join or import can't be undone here")
    progress.next()
    #expect(progress.page == .units)
    progress.back()
    #expect(progress.page == result)
    progress.next()
    // Skip means the region's units, except for those a backup brought.
    fixture.defaults.set("fluidOunces", forKey: "bottleVolumeUnit")
    progress.skip()
    #expect(progress.page == .details)
    #expect(fixture.units.first == (result == .restored ? "fluidOunces" : "milliliters"))
  }

  @Test func knownBirthDetailsAreNotAskedFor() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    let progress = fixture.launch()
    progress.skip()
    progress.completed(.joined)
    progress.hasBirthDetails = true
    progress.next()
    #expect(progress.position == 6)
    #expect(progress.segments == 6)
    progress.next()
    #expect(!progress.isShown)
  }

  /// The warning outlives a restart, and an empty log the app opened behind it.
  @Test(arguments: [FirstRunGate.Log.absent, .empty])
  func anUnconfirmedRemovalIsSaidBeforePageOne(_ log: FirstRunGate.Log) throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    let warning = FirstRunState.Warning(subject: .phone, wasOwner: false)
    let progress = fixture.launch()
    progress.next()
    try progress.warn(warning)
    fixture.log = log
    #expect(fixture.launch().screen == .warning(warning))
    let again = fixture.launch()
    #expect(again.screen == .warning(warning))
    again.acceptWarning()
    #expect(again.page == .welcome)
    #expect(fixture.launch().page == .welcome)
  }

  @Test func anUnfinishedEraseKeepsToday() throws {
    let fixture = try Fixture()
    defer { fixture.clean() }
    fixture.blocked = true
    let progress = fixture.launch()
    #expect(!progress.isShown)
    #expect(try fixture.file.read() == nil)
    fixture.blocked = false
    progress.decide()
    #expect(progress.page == .welcome)
  }

  @Test func theReplayKeepsNothing() throws {
    let replay = FirstRunProgress.replay()
    var pages: [FirstRunState.Page] = []
    while let page = replay.page {
      pages.append(page)
      replay.next()
    }
    #expect(pages == [.welcome, .practice, .today, .widgets])
    let skipped = FirstRunProgress.replay()
    skipped.skip()
    #expect(!skipped.isShown)
  }
}
