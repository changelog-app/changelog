import Core
import SwiftUI
import UIKit

struct EstimateRefresh: ViewModifier {
  let store: QuickLogStore
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    let clockChange = NotificationCenter.default.publisher(
      for: UIApplication.significantTimeChangeNotification)
    let returning = NotificationCenter.default.publisher(
      for: UIApplication.willEnterForegroundNotification)
    content
      // Before the first frame back: `.active` comes too late, and a journal read would be too slow.
      .onReceive(returning) { _ in store.updateEstimateClock() }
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

struct EstimatePresentation: DynamicProperty {
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone
  private var preferences = SettingsPreferences()

  var isEnabled: Bool { preferences.estimateEnabled }

  func copy(for summary: Summary, now: Date) -> EstimateDetailsCopy {
    var calendar = calendar
    calendar.timeZone = timeZone
    return EstimateDetailsCopy(
      result: summary.nextFeedEstimate(
        preference: preferences.estimatePreference, now: now, calendar: calendar),
      now: now, calendar: calendar, timeZone: timeZone,
      fallbackSource: preferences.estimateFallbackSource)
  }
}

struct EstimateBox: View {
  let copy: EstimateDetailsCopy
  let cardFocused: AccessibilityFocusState<Bool>.Binding
  let openSettings: () -> Void
  let openDetails: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    switch copy.result.estimate {
    case .off:
      offCard
    case .running:
      EmptyView()
    case .noFeed, .around:
      detailsCard(copy)
    }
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
    Button(action: openDetails) {
      row(copy.cardTitle, detail: copy.footnote())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(copy.cardLabel)
    .accessibilityHint("Shows estimate details")
    .accessibilityIdentifier("nextFeedEstimate")
    .accessibilityFocused(cardFocused)
  }

  private func row(_ title: Text, detail: Text?) -> some View {
    Group {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            clockGlyph
            Spacer()
            disclosure
          }
          lines(title, detail: detail)
        }
      } else {
        HStack(spacing: Pebble.Spacing.estimateIconGap) {
          clockGlyph
          lines(title, detail: detail)
          disclosure
        }
      }
    }
    .padding(.vertical, 4)
    .frame(minHeight: Pebble.Size.rowMinHeightToday)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var clockGlyph: some View {
    Image(systemName: "clock")
      .font(.title2)
      .foregroundStyle(
        contrast == .increased ? palette.estimateOutline(for: contrast) : palette.logButtonGlyph
      )
      .accessibilityHidden(true)
  }

  private var disclosure: some View {
    Image(systemName: "chevron.forward")
      .font(Pebble.TypeStyle.pillLabel)
      .foregroundStyle(palette.logButtonGlyph)
      .accessibilityHidden(true)
  }

  private func lines(_ title: Text, detail: Text?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      title.font(Pebble.TypeStyle.estimate)
      if let detail {
        detail.font(Pebble.TypeStyle.estimateFootnote)
          .foregroundStyle(palette.textSecondary)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
