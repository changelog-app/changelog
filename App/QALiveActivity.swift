#if DEBUG && targetEnvironment(simulator)
  import ActivityKit
  import SwiftUI

  struct QALiveActivity: View {
    @Environment(\.colorScheme) private var scheme
    let board: String
    private var palette: PebblePalette { scheme == .dark ? .dark : .light }

    var body: some View {
      let nursing = sample(.nursing, minutes: 150)
      let pump = sample(.pumping, minutes: 14)
      VStack(spacing: 12) {
        if board == "lock" {
          SettingsTray(title: "Customize") {
            LiveActivitySetting(isOn: .constant(true))
            LiveActivitySetting(isOn: .constant(false))
          }
          lock(nursing)
          lock(pump)
          lock(sample(nil, minutes: 2))
        } else {
          island(nursing)
          island(pump)
          HStack {
            compact(nursing)
            compact(pump)
          }
          island(sample(.nursing, minutes: 150, switched: true))
          Group {
            lock(nursing)
            lock(pump)
          }
          .dynamicTypeSize(.accessibility5)
        }
      }
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(palette.background)
      .environment(\.pebblePalette, palette)
    }

    private func sample(
      _ kind: FeedTimerKind?, minutes: Int, switched: Bool = false
    ) -> FeedTimerFace {
      let start = Date.now.addingTimeInterval(-Double(minutes * 60 + 5))
      return FeedTimerFace(
        sessionID: kind == .nursing
          ? "00000000-0000-4000-8000-000000000001" : "00000000-0000-4000-8000-000000000002",
        kind: kind,
        state: .init(startedAtMs: Int(start.timeIntervalSince1970 * 1_000), endedAtMs: nil),
        switched: switched)
    }

    private func lock(_ face: FeedTimerFace) -> some View {
      face.card(expanded: false)
        .background(palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 24))
    }

    private func island(_ face: FeedTimerFace) -> some View {
      face.card(expanded: true)
        .padding(14)
        .background(.black, in: RoundedRectangle(cornerRadius: 32))
    }

    private func compact(_ face: FeedTimerFace) -> some View {
      HStack {
        HStack {
          face.compactLeading
          face.compactTrailing
        }
        .padding(8)
        .background(.black, in: Capsule())
        face.minimal.padding(8).background(.black, in: Circle())
      }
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
