import SwiftUI

/// Saves the Live Activity preference and updates running activities to match.
struct LiveActivityToggle: View {
  @AppStorage("liveActivityEnabled", store: .standard) private var enabled = true

  var body: some View {
    // Passing `change` itself crashes the Swift 6.3 compiler in the Xcode 26.6 build.
    LiveActivitySetting(isOn: Binding(get: { enabled }, set: { change($0) }))
  }

  private func change(_ enabled: Bool) {
    self.enabled = enabled
    FeedTimers.preferenceChanged(
      enabled: enabled, events: PracticePushRuntime.shared.store.events)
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
