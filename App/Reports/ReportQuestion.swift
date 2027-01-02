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
            Reports never contain your entries, notes or names, or what time you logged something. \
            They go to Sentry, a company that collects them for me in the United States.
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
        if isQuiet, AppReports.shared.asks { asks = true }
      }
      .fullScreenCover(isPresented: $asks) {
        ReportQuestionCover {
          AppReports.shared.answer($0)
          asks = false
        }
      }
  }

  /// Nobody is asked while a feed runs or something else is open.
  private var isQuiet: Bool {
    root.store.summary != nil && root.store.summary?.openNursing == nil && !root.isLogBusy
      && !UIApplication.shared.presentsSheet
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
    let isOpen = active && store.summary != nil && !firstRun.isShown
    content
      .onChange(of: active, initial: true) { _, active in
        if active { AppReports.checkLaunch() } else { reports.dropAll() }
      }
      .onChange(of: firstRun.isShown, initial: true) { _, shown in
        if shown { AppReports.launch = nil }
      }
      .onChange(of: isOpen, initial: true) { _, isOpen in
        guard isOpen, let launch = AppReports.launch else { return }
        AppReports.launch = nil
        reports.begin(.firstScreen, at: launch)
        reports.end(.firstScreen)
      }
      .task(id: [isOpen, reports.answer == .agreed]) {
        guard isOpen else { return }
        await reports.opened { (store.entries.count, state) }
      }
      .onChange(of: store.savedCount) { reports.entryShows() }
      .onChange(of: store.failedCount) { reports.drop(.ringSave, .drawerSave) }
      .onChange(of: root.routing.page) { _, page in
        if page == .trends { reports.end(.trendsOpen) } else { reports.drop(.trendsOpen) }
      }
  }

  private var state: [ReportDay.Feature] {
    var state: [ReportDay.Feature] = []
    if root.caregiverFlow?.liveMembership != nil { state.append(.sharing) }
    if SettingsPreferences().estimateEnabled { state.append(.estimate) }
    return state
  }
}

/// How smoothly the list scrolls, for reports.
struct ScrollSpeed: ViewModifier {
  @State private var watch = ScrollWatch()

  func body(content: Content) -> some View {
    content
      .onScrollPhaseChange { _, phase in
        if phase == .idle {
          if let late = watch.end() { AppReports.shared.add(.listScroll, late) }
        } else if AppReports.shared.answer == .agreed {
          watch.begin()
        }
      }
      .onDisappear { _ = watch.end() }
  }
}
