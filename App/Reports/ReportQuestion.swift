import Core
import SwiftUI

/// The one question, with the same words as the last page of the introduction and for people who update.
/// Both answers look the same, and each is one tap.
struct ReportQuestion: View {
  var back: (() -> Void)?
  let answer: (Bool) -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(spacing: 0) {
      FirstRunBody {
        FirstRunHeading(
          title: "Share crash and usage reports?",
          text: "They show me what breaks, what’s slow and which parts of the app get used."
        )
        .padding(.bottom, 20)
        FirstRunPair {
          FirstRunCard(
            title: "Share", detail: "You can stop any time in Settings.", id: "reportsShare"
          ) { answer(true) }
          FirstRunCard(
            title: "Don’t share", detail: "Everything works the same.", id: "reportsDecline"
          ) { answer(false) }
        }
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        FirstRunNote(
          text: """
            Reports never contain your entries, notes or names. They show when you use the app, but \
            not what you log. They go to Sentry, a company that collects them for me in the United States.
            """
        )
        .padding(.vertical, 16)
        .accessibilityIdentifier("reportsNote")
        Link("Privacy policy", destination: SettingsView.privacyPolicy)
          .modifier(FirstRunFont(size: Pebble.FirstRun.note, weight: .semibold))
          .foregroundStyle(palette.logButtonGlyph)
          .frame(minHeight: Pebble.Size.minTapTarget)
          .accessibilityHint("Opens in your browser")
          .accessibilityIdentifier("reportsPolicy")
      }
      if let back { FirstRunActions(back: back) }
    }
  }
}

/// Over Settings, once, for someone who has the app already.
private struct ReportQuestionCover: View {
  let answer: (Bool) -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    ReportQuestion(answer: answer)
      .padding(.top, Pebble.FirstRun.segmentsBottom)
      .background { PebbleBackground() }
      .foregroundStyle(palette.textPrimary)
  }
}

struct ReportsToggle: View {
  let reports: AppReports

  var body: some View {
    let title: LocalizedStringKey = "Share reports"
    let isOn = reports.answer == .agreed
    Toggle(isOn: Binding(get: { isOn }, set: { reports.answer($0) })) {
      SettingsRow(
        title: title, symbol: "chart.bar", subtitle: "Crashes, speed and features used",
        stackTrailing: true
      ) {
        PebbleSwitchTrack(isOn: isOn)
      }
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .accessibilityIdentifier("shareReports")
    .onAppear { reports.read() }
  }
}

/// Asks in Settings. Inside the root's colors and font, which the question takes over.
struct ReportsAsk: ViewModifier {
  let root: PebbleRoot
  @State private var asks = false

  func body(content: Content) -> some View {
    content
      .onChange(of: root.routing.settingsVisits) {
        let isQuiet = AppReports.isQuiet(
          root.store.summary, isBusy: root.routing.isBusy,
          hasSheet: UIApplication.shared.presentsSheet)
        if isQuiet, AppReports.shared.asks { asks = true }
      }
      .fullScreenCover(isPresented: $asks) {
        ReportQuestionCover {
          AppReports.shared.answer($0)
          asks = false
        }
      }
  }
}

/// Tells the reports what happens on screen. Reads the store by itself: a save doesn't draw the root again.
struct ReportsWatch: ViewModifier {
  let root: PebbleRoot
  private let reports = AppReports.shared
  private let firstRun = FirstRunProgress.shared

  init(root: PebbleRoot) { self.root = root }

  func body(content: Content) -> some View {
    let store = root.store
    let active = root.scenePhase == .active
    // A log that can't be read is no reason to keep quiet about it.
    let isRead = store.summary != nil || store.phase == .unavailable
    let isOpen = active && isRead && !firstRun.isShown
    content
      .onChange(of: root.scenePhase, initial: true) { _, new in moves(to: new) }
      .onChange(of: store.summary.map { $0.openNursing != nil }, initial: true) { _, runs in
        if let runs { reports.hidesCode(runs) }
      }
      .onChange(of: firstRun.isShown, initial: true) { _, shown in
        if shown { reports.drop(.openApp) }
      }
      .onChange(of: isOpen, initial: true) { _, isOpen in
        guard isOpen else { return }
        if store.summary == nil { reports.drop(.openApp) } else { reports.end(.openApp) }
      }
      .onChange(of: store.phase) { old, new in
        if old == .working, new == .ready { reports.end(.comeBack) }
      }
      .task(id: [isOpen, reports.answer == .agreed]) {
        guard isOpen else { return }
        guard await reports.opened({ state }) else { return }
        Report.note(.permissions, ReportPermissions.now)
        if PhoneErase.blocked { Report.problem(.finishErase) }
      }
      .onChange(of: store.savedCount) { reports.entryShows() }
      .onChange(of: store.failedCount) {
        reports.drop(.saveFromRing, .saveFromDrawer)
        Report.note(.notSaved)
      }
      .onChange(of: root.routing.page) { _, page in
        let words: [MainPage: ReportWord] = [
          .today: .today, .trends: .trends, .settings: .settings,
        ]
        Report.note(.page, [.page: words[page] ?? .today])
        if page == .trends { reports.end(.openTrends) } else { reports.drop(.openTrends) }
      }
  }

  private func moves(to new: ScenePhase) {
    switch new {
    case .active:
      AppReports.isLaidOut()
      reports.comesToScreen(isLate: AppReports.isLate())
    case .background: reports.left()
    default: reports.dropAll()
    }
  }

  private var state: [ReportFeature] {
    var state: [ReportFeature] = []
    if root.caregiverFlow?.liveMembership != nil { state.append(.sharing) }
    if SettingsPreferences().estimateEnabled { state.append(.estimate) }
    return state
  }
}

/// How smoothly the list scrolls, for reports.
struct ScrollSpeed: ViewModifier {
  @State private var watch = ScrollWatch()
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in
        if phase == .idle {
          if let (late, seconds) = watch.end() { AppReports.shared.scrolled(late, for: seconds) }
        } else if AppReports.shared.answer == .agreed, scenePhase == .active {
          watch.begin()
        }
      }
      .onChange(of: scenePhase) { _, phase in if phase != .active { watch.stop() } }
      .onDisappear { watch.stop() }
  }
}
