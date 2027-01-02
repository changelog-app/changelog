import Core
import Foundation
import Observation

/// Which page of the introduction is on screen. The views only ask and tell.
@MainActor @Observable
final class FirstRunProgress: Identifiable {
  typealias Page = FirstRunState.Page

  enum Screen: Equatable {
    case undecided, today
    case warning(FirstRunState.Warning)
    case page(Page)
  }

  /// What the phone answers, so that tests can answer for it.
  struct Phone {
    var file: FirstRunFile
    var blocked: () -> Bool
    var log: () -> FirstRunGate.Log
    var usUnits: () -> Bool
    var defaults = UserDefaults.standard
    /// The Keychain outlives a deleted app. A new start is signed out.
    var forgetSession: () throws -> Void
    /// Whether crash and usage reports are still an open question. Never in a build that can't send any.
    var asksReports: () -> Bool = { false }
  }

  static let features: [Page] = [.practice, .today, .widgets]

  private(set) var screen: Screen
  /// Moves the next page in from the right, the one before from the left.
  private(set) var forward = true
  /// From Settings: four pages that never look anything up or write anything.
  let replays: Bool
  /// The log already has both details, so nobody is asked for them.
  var hasBirthDetails = false
  /// Stays as it was at the start: the answer on the last page must not take that page away.
  private(set) var asksReports = false
  @ObservationIgnored private let phone: Phone?
  @ObservationIgnored private var state = FirstRunState()
  /// A fresh start that is due, for as long as its file can't say so.
  @ObservationIgnored private var due: FirstRunState?

  init(phone: Phone) {
    self.phone = phone
    replays = false
    screen = .undecided
  }

  private init() {
    phone = nil
    replays = true
    screen = .page(.welcome)
  }

  static func replay() -> FirstRunProgress { FirstRunProgress() }

  var isShown: Bool {
    switch screen {
    case .undecided, .today: false
    case .warning, .page: true
    }
  }

  var page: Page? { if case .page(let page) = screen { page } else { nil } }

  var segments: Int { replays ? 4 : 7 - (hasBirthDetails ? 1 : 0) + (asksReports ? 1 : 0) }

  /// 1 to `segments`.
  var position: Int {
    switch page {
    case .welcome, nil: 1
    case .practice: 2
    case .today: 3
    case .widgets: 4
    case .begin, .bring, .joined, .imported, .restored: 5
    case .units: 6
    case .details: min(7, segments)
    case .reports: segments
    }
  }

  func decide() {
    guard let phone else { return }
    var unread: (any Error)?
    let decision = Report.timed(.checkIntroduction) {
      FirstRunGate.decide(
        blocked: phone.blocked(),
        state: {
          do { return try phone.file.read() ?? due } catch {
            unread = error
            throw error
          }
        }, log: phone.log)
    }
    state = FirstRunState()
    switch decision {
    case .resume, .fresh, .warning: asksReports = phone.asksReports()
    default: break
    }
    switch decision {
    case .undecided:
      // Before the first unlock it can't be read, and that is no problem.
      if let unread {
        Report.problem(.decideIntroduction, unread)
      } else {
        Report.problem(.decideIntroduction)
      }
      screen = .undecided
    case .today: screen = .today
    case .markFinished:
      // Unsaved, it is decided again next time, with the same answer.
      try? phone.file.write(FirstRunState(finished: true))
      screen = .today
    case .signOut:
      guard forgetSession(phone) else { return }
      try? phone.file.write(FirstRunState(finished: true))
      screen = .today
    case .warning(let warning): screen = .warning(warning)
    case .resume(let saved):
      state = saved
      screen = saved.page.map(Screen.page) ?? .undecided
      if page == .reports, !asksReports { finish() }
    case .fresh: start(phone)
    }
  }

  private func start(_ phone: Phone) {
    guard forgetSession(phone) else { return }
    PhoneSettingsReset.presetUnits(inUS: phone.usUnits(), defaults: phone.defaults)
    // Unsaved, the next page tries again. Today must not open instead.
    show(.welcome)
  }

  /// Saved before it is tried: the app opens an empty log behind a start that has to wait.
  private func forgetSession(_ phone: Phone) -> Bool {
    let waiting = FirstRunState(signsOut: true)
    due = waiting
    try? phone.file.write(waiting)
    do { try phone.forgetSession() } catch {
      Report.problem(.clearOldSession, error)
      screen = .undecided
      return false
    }
    due = nil
    return true
  }

  /// The phone was erased. A saved state without a page means page 1 comes next.
  func startOver(warning: FirstRunState.Warning?) throws {
    try phone?.file.write(FirstRunState(warning: warning))
  }

  func acceptWarning() {
    guard case .warning = screen else { return }
    do { try startOver(warning: nil) } catch { return Report.problem(.saveIntroduction, error) }
    decide()
  }

  func next() {
    switch page {
    case .welcome: show(.practice)
    case .practice: show(.today)
    case .today: show(.widgets)
    case .widgets: if replays { finish() } else { show(.begin) }
    case .begin, .bring, .joined, .imported, .restored: show(.units)
    case .units: if hasBirthDetails { finishSetup() } else { show(.details) }
    case .details: finishSetup()
    case .reports: finish()
    case nil: break
    }
  }

  private func finishSetup() { if asksReports { show(.reports) } else { finish() } }

  /// Whether Today comes after this page.
  var isLast: Bool {
    switch page {
    case .units: hasBirthDetails && !asksReports
    case .details: !asksReports
    default: page == .reports
    }
  }

  func back() {
    switch page {
    case .practice: show(.welcome, forward: false)
    case .today: show(.practice, forward: false)
    case .widgets: show(.today, forward: false)
    case .begin: show(.widgets, forward: false)
    case .bring: show(.begin, forward: false)
    case .units: show(state.result ?? .begin, forward: false)
    case .details: show(.units, forward: false)
    case .reports: show(hasBirthDetails ? .units : .details, forward: false)
    default: break
    }
  }

  func skip() {
    switch page {
    case .welcome, .practice, .today, .widgets: if replays { finish() } else { show(.begin) }
    case .units:
      if let phone, !state.keepsUnits {
        PhoneSettingsReset.presetUnits(inUS: phone.usUnits(), defaults: phone.defaults)
      }
      next()
    default: next()
    }
  }

  /// Whether the units are still the ones this phone's region suggests.
  func isRegional(_ bottle: VolumeUnit, _ growth: GrowthUnits) -> Bool {
    guard let phone, !state.keepsUnits else { return false }
    return phone.usUnits()
      ? bottle == .fluidOunces && growth == .imperial : bottle == .milliliters && growth == .metric
  }

  func bring() { show(.bring) }

  func completed(_ page: Page) {
    guard [.joined, .imported, .restored].contains(page) else { return }
    state.result = page
    state.keepsUnits = page == .restored
    show(page)
  }

  func finish() {
    guard isShown else { return }
    if let phone {
      // Unsaved, the pages could come back at the next launch. They must not hold anyone up now.
      Report.attempt(.saveIntroduction) { try phone.file.write(FirstRunState(finished: true)) }
    }
    screen = .today
  }

  private func show(_ page: Page, forward: Bool = true) {
    self.forward = forward
    state.page = page
    Report.attempt(.saveIntroduction) { try phone?.file.write(state) }
    screen = .page(page)
  }
}
