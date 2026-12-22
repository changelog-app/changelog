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
  @Environment(\.colorSchemeContrast) private var contrast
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
      row(Text("Next feed estimate is off"), detail: Text("Turn it on in Settings."))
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
      row(copy.cardTitle, detail: copy.footnote())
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

  private func row(_ title: Text, detail: Text?) -> some View {
    HStack(spacing: Pebble.Spacing.estimateIconGap) {
      Image(systemName: "clock")
        .font(.title2)
        .foregroundStyle(
          contrast == .increased ? palette.estimateOutline(for: contrast) : palette.logButtonGlyph
        )
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        title.font(Pebble.TypeStyle.estimate)
        if let detail {
          detail.font(Pebble.TypeStyle.estimateFootnote)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.forward")
        .font(Pebble.TypeStyle.pillLabel)
        .foregroundStyle(palette.logButtonGlyph)
        .accessibilityHidden(true)
    }
    .padding(.vertical, 4)
    .frame(minHeight: Pebble.Size.rowMinHeightToday)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}
