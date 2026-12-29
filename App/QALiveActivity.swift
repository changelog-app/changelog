#if DEBUG && targetEnvironment(simulator)
  import ActivityKit
  import Core
  import SwiftUI

  /// The setting and the Lock Screen's cards, as the app draws them.
  struct QALiveActivity: View {
    @Environment(\.colorScheme) private var scheme
    private var palette: PebblePalette { scheme == .dark ? .dark : .light }

    var body: some View {
      VStack(spacing: 12) {
        SettingsTray(title: "Customize") {
          LiveActivitySetting(isOn: .constant(true))
          LiveActivitySetting(isOn: .constant(false))
        }
        card(.nursing, minutes: 14, side: .left)
        card(.nursing, minutes: 150, side: nil)
        card(nil, minutes: 2, side: nil)
      }
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(palette.background)
      .environment(\.pebblePalette, palette)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("live-activity-board")
    }

    private func card(_ kind: FeedTimerKind?, minutes: Int, side: Side?) -> some View {
      let start = Date.now.addingTimeInterval(-Double(minutes * 60 + 5))
      return FeedTimerFace(
        sessionID: "00000000-0000-4000-8000-000000000001", kind: kind,
        state: .init(
          startedAtMs: Int(start.timeIntervalSince1970 * 1_000), endedAtMs: nil, side: side)
      )
      .card(expanded: false)
      .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 24))
    }
  }

  struct QATimerProbe: View {
    let session: UUID
    @State private var active = false

    var body: some View {
      Text("Timer status")
        .font(.system(size: 1))
        .foregroundStyle(.clear)
        .accessibilityIdentifier("qaTimerStatus")
        .accessibilityValue(active ? "active" : "waiting")
        .task(id: session) {
          await FeedTimers.drain()
          while !Task.isCancelled {
            active = Activity<FeedTimerAttributes>.activities.contains {
              UUID(uuidString: $0.attributes.sessionID) == session && $0.activityState == .active
            }
            if active { return }
            try? await Task.sleep(for: .milliseconds(250))
          }
        }
    }
  }
#endif
