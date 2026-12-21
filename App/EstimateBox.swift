import Core
import SwiftUI
import UIKit

struct EstimateRefresh: ViewModifier {
  let store: QuickLogStore
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    let clockChange = NotificationCenter.default.publisher(
      for: UIApplication.significantTimeChangeNotification)
    content
      .onReceive(clockChange) { _ in
        Task { await store.refreshEstimate() }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
        Task { await store.refreshEstimate() }
      }
      .task(id: scenePhase == .active ? store.estimateNow : nil) {
        guard scenePhase == .active else { return }
        await store.refreshAtNextFeedStart()
      }
  }
}

struct EstimateBox: View {
  let summary: Summary
  let now: Date
  let store: QuickLogStore
  let openSettings: () -> Void

  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone
  private var preferences = SettingsPreferences()
  @Environment(\.pebblePalette) private var palette
  @State private var showsDetails = false
  @State private var wantsSettings = false
  @AccessibilityFocusState private var cardFocused: Bool

  // Xcode 26.6 (nightly CodeQL `build`) keeps the memberwise init private beside `preferences`.
  init(summary: Summary, now: Date, store: QuickLogStore, openSettings: @escaping () -> Void) {
    self.summary = summary
    self.now = now
    self.store = store
    self.openSettings = openSettings
  }

  var body: some View {
    let calendar = calendarWithTimeZone
    let estimate = summary.nextFeedEstimate(
      preference: preferences.estimatePreference, now: now, calendar: calendar)
    let copy = EstimateDetailsCopy(
      result: estimate, now: now, calendar: calendar, timeZone: timeZone,
      fallbackSource: preferences.estimateFallbackSource)
    Group {
      switch estimate.estimate {
      case .off:
        offCard
      case .running:
        EmptyView()
      case .noFeed, .around:
        detailsCard(copy)
      }
    }
    .sheet(isPresented: $showsDetails, onDismiss: detailsDismissed) {
      if estimate.estimate != .running, estimate.estimate != .off {
        EstimateDetailsSheet(copy: copy, store: store) {
          wantsSettings = true
          showsDetails = false
        }
      }
    }
    .onChange(of: estimate.estimate) {
      if estimate.estimate == .running || estimate.estimate == .off { showsDetails = false }
    }
  }

  private var calendarWithTimeZone: Calendar {
    var calendar = calendar
    calendar.timeZone = timeZone
    return calendar
  }

  private var offCard: some View {
    Button(action: openSettings) {
      card(
        Text("Next feed estimate is off"), detail: Text("Turn it on in Settings."),
        icon: "clock", inlineCue: false)
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens Settings")
    .accessibilityIdentifier("nextFeedEstimate")
  }

  private func detailsCard(_ copy: EstimateDetailsCopy) -> some View {
    Button {
      cardFocused = false
      showsDetails = true
    } label: {
      ViewThatFits(in: .horizontal) {
        card(copy.cardTitle, detail: copy.footnote(), icon: "clock", inlineCue: true)
        card(copy.cardTitle, detail: copy.footnote(), icon: "chevron.right", inlineCue: false)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(copy.cardLabel)
    .accessibilityHint("Shows estimate details")
    .accessibilityIdentifier("nextFeedEstimate")
    .accessibilityFocused($cardFocused)
  }

  private func detailsDismissed() {
    if wantsSettings {
      wantsSettings = false
      openSettings()
    } else if summary.openNursing == nil {
      cardFocused = true
    }
  }

  private func card(
    _ title: Text, detail: Text?, icon: String, inlineCue: Bool
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Pebble.Spacing.estimateIconGap) {
      Image(systemName: icon)
        .font(Pebble.TypeStyle.estimate)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        if inlineCue && detail == nil {
          cuedLine(title.font(Pebble.TypeStyle.estimate))
        } else {
          title.font(Pebble.TypeStyle.estimate)
          if let detail {
            if inlineCue {
              cuedLine(detail.font(Pebble.TypeStyle.estimateFootnote))
                .foregroundStyle(palette.textSecondary)
            } else {
              detail
                .font(Pebble.TypeStyle.estimateFootnote)
                .foregroundStyle(palette.textSecondary)
            }
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.estimatePaddingHorizontal)
    .padding(.vertical, Pebble.Spacing.estimatePaddingVertical)
    .frame(minHeight: Pebble.Size.minTapTarget)
    .contentShape(Rectangle())
    .modifier(EstimateOutline())
    .accessibilityElement(children: .combine)
  }

  struct EstimateOutline: ViewModifier {
    @Environment(\.pebblePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
      content.overlay {
        RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox)
          .strokeBorder(
            palette.estimateOutline(for: contrast),
            style: StrokeStyle(
              lineWidth: Pebble.Size.estimateStroke, dash: Pebble.Size.estimateDash)
          )
          .accessibilityHidden(true)
          .allowsHitTesting(false)
      }
    }
  }

  private func cuedLine(_ text: Text) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      text
      Text("Details ›")
        .font(Pebble.TypeStyle.estimateFootnote.weight(.semibold))
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
    }
    .fixedSize(horizontal: true, vertical: false)
  }
}
