import Core
import SwiftUI

/// The introduction on a new or erased iPhone, in place of the tabs, or again from Settings.
struct FirstRunView: View {
  let progress: FirstRunProgress
  let store: QuickLogStore
  var flow: CaregiverFlow?
  @State private var practice = FirstRunPracticeModel()
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      switch progress.screen {
      case .warning(let warning): FirstRunWarning(warning: warning, accept: progress.acceptWarning)
      case .page(let page):
        FirstRunSegments(position: progress.position, count: progress.segments)
        ZStack {
          screen(page).id(page).transition(turn)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .simultaneousGesture(swipe)
      case .undecided, .today: Color.clear
      }
    }
    .animation(.easeInOut(duration: 0.28), value: progress.page)
    .padding(.top, Pebble.FirstRun.segmentsBottom)
    .background { PebbleBackground() }
    .foregroundStyle(palette.textPrimary)
    .environment(
      \.firstRunPosition,
      progress.page == nil ? "" : "page \(progress.position) of \(progress.segments)"
    )
    .task { if !progress.replays { await store.refresh() } }
    .onChange(of: details, initial: true) { progress.hasBirthDetails = details }
    .onChange(of: progress.isShown) { _, shown in if progress.replays, !shown { dismiss() } }
  }

  private var details: Bool {
    !progress.replays && store.birth.values.birthDate != nil && store.birth.values.sex != nil
  }

  private var turn: AnyTransition {
    if reduceMotion { return .opacity }
    return progress.forward
      ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
      : .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
  }

  @ViewBuilder private func screen(_ page: FirstRunState.Page) -> some View {
    switch page {
    case .welcome: FirstRunWelcome(progress: progress, store: store, flow: flow)
    case .practice: feature { FirstRunPractice(model: practice) }
    case .today: feature { FirstRunToday() }
    case .widgets: feature(progress.replays ? "Done" : "Continue") { FirstRunWidgets() }
    case .begin: FirstRunBegin(progress: progress, store: store, flow: flow)
    case .bring: FirstRunBring(progress: progress, store: store)
    case .joined, .imported, .restored: FirstRunResult(progress: progress)
    case .units:
      feature(progress.isLast ? "Open Today" : "Continue") {
        FirstRunUnits(progress: progress)
      }
    case .details: FirstRunDetails(progress: progress, store: store)
    case .reports:
      ReportQuestion(back: progress.back) {
        AppReports.shared.answer($0)
        progress.next()
      }
    }
  }

  private func feature<Content: View>(
    _ next: String = "Continue", @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(spacing: 0) {
      content()
      FirstRunActions(back: progress.back, skip: progress.skip, next: (next, progress.next))
    }
  }

  /// Only through the pages that show something: a swipe never signs in, picks or agrees.
  private var swipe: some Gesture {
    DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { drag in
      guard let page = progress.page, FirstRunProgress.features.contains(page) else { return }
      // Bottle keeps its whole gesture, also when it ends far away.
      if page == .practice, practice.bottleFrame.contains(drag.startLocation) { return }
      let (across, down) = (drag.translation.width, drag.translation.height)
      guard abs(across) > 60, abs(across) > 2 * abs(down) else { return }
      if across < 0 { progress.next() } else { progress.back() }
    }
  }
}

/// The erase worked here, but nobody knows about the server. Said before anything else.
private struct FirstRunWarning: View {
  let warning: FirstRunState.Warning
  let accept: () -> Void

  var body: some View {
    FirstRunBody {
      FirstRunHeading(title: "Before you start again", text: text)
    }
    FirstRunActions(next: ("OK", accept))
  }

  private var text: String {
    switch warning.subject {
    case .phone:
      PhoneRemoval.unconfirmed.message(isOwner: warning.wasOwner)
    case .account:
      "Journal erased from this iPhone. "
        + "Changelog couldn't confirm the server deleted your account."
    }
  }
}
