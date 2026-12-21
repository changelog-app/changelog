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
  let openSettings: () -> Void

  @Environment(\.calendar) private var calendar
  private var preferences = SettingsPreferences()
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  // Xcode 26.6 (nightly CodeQL `build`) keeps the memberwise init private beside `preferences`.
  init(summary: Summary, now: Date, openSettings: @escaping () -> Void) {
    self.summary = summary
    self.now = now
    self.openSettings = openSettings
  }

  var body: some View {
    let preference = preferences.estimatePreference
    let estimate = summary.nextFeedEstimate(preference: preference, now: now, calendar: calendar)
    switch estimate.estimate {
    case .off:
      Button(action: openSettings) {
        card(
          Text("Next feed estimate is off"),
          detail: Text("Turn it on in Settings.")
        )
        .frame(minHeight: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens Settings")
      .accessibilityIdentifier("nextFeedEstimate")
    case .noFeed:
      card(Text("Next feed estimate: after the first feed"))
        .accessibilityIdentifier("nextFeedEstimate")
    case .running:
      EmptyView()
    case .around(let date):
      let time = Text(date.formatted(date: .omitted, time: .shortened)).bold()
      let detail = intervalFootnote(estimate.basis, preference)
      card(Text("Next feed estimate: around \(time)"), detail: detail)
        .accessibilityIdentifier("nextFeedEstimate")
    }
  }

  private func intervalFootnote(
    _ basis: FeedEstimate.Basis?, _ preference: EstimatePreference
  ) -> Text? {
    switch (basis, preference) {
    case (.learned, _):
      Text("Based on recent feeds.")
    case (.learning, .automatic(let minutes)):
      Text("Using \(interval(minutes)) until there are enough feeds.")
    case (.fixed, .fixed(let minutes)):
      Text("Every \(interval(minutes)), from your setting")
    default:
      nil
    }
  }

  private func interval(_ intervalMinutes: Int) -> Text {
    let hours = intervalMinutes / 60
    let minutes = intervalMinutes % 60
    if hours == 0 { return Text("\(minutes) min") }
    if minutes == 0 { return Text("\(hours) h") }
    return Text("\(hours) h \(minutes) min")
  }

  private func card(_ title: Text, detail: Text? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Pebble.Spacing.estimateIconGap) {
      Image(systemName: "clock")
        .font(Pebble.TypeStyle.estimate)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        title.font(Pebble.TypeStyle.estimate)
        if let detail {
          detail
            .font(Pebble.TypeStyle.estimateFootnote)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.estimatePaddingHorizontal)
    .padding(.vertical, Pebble.Spacing.estimatePaddingVertical)
    .overlay {
      RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox)
        .strokeBorder(
          palette.estimateOutline(for: contrast),
          style: StrokeStyle(
            lineWidth: Pebble.Size.estimateStroke, dash: Pebble.Size.estimateDash)
        )
    }
    .accessibilityElement(children: .combine)
  }
}
