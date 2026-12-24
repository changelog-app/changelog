import SwiftUI

/// Saves the Live Activity preference and updates running activities to match.
struct LiveActivityToggle: View {
  @AppStorage("liveActivityEnabled", store: .standard) private var enabled = true

  var body: some View {
    LiveActivitySetting(isOn: Binding(get: { enabled }, set: change))
  }

  private func change(_ enabled: Bool) {
    self.enabled = enabled
    let runtime = PracticePushRuntime.shared
    FeedTimers.preferenceChanged(
      enabled: enabled, events: runtime.store.events, practice: runtime.live.entries)
    runtime.liveActivityChanged()
  }
}

struct LiveActivitySetting: View {
  @Binding var isOn: Bool

  var body: some View {
    let title: LocalizedStringKey = "Live Activity"
    Toggle(isOn: $isOn) {
      SettingsRow(title: title, symbol: "platter.filled.top.iphone", stackTrailing: true) {
        PebbleSwitchTrack(isOn: isOn)
      }
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .accessibilityIdentifier("liveActivityEnabled")
  }
}
