#if DEBUG && targetEnvironment(simulator)
  import ActivityKit
  import Core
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
        } else if board.hasPrefix("sides") {
          sides
        } else {
          island(nursing)
          island(pump)
          HStack {
            compact(nursing)
            compact(pump)
          }
          island(sample(.nursing, minutes: 150, side: .right, switched: true))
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

    @ViewBuilder private var sides: some View {
      let left = sample(.nursing, minutes: 14, side: .left)
      let right = sample(.nursing, minutes: 150, side: .right)
      let both = sample(.nursing, minutes: 860, side: .both)
      let none = sample(.nursing, minutes: 14)
      if board == "sides-lock" {
        lock(left)
        lock(right)
        lock(both)
        lock(none)
      } else if board == "sides-ax" {
        Group {
          lock(left).frame(maxHeight: 160)
          lock(right).frame(maxHeight: 160)
          lock(none).frame(maxHeight: 160)
          island(right).frame(maxHeight: 151)
        }
        .dynamicTypeSize(.accessibility5)
      } else {
        island(left)
        island(right)
        island(none)
        HStack {
          compact(left)
          compact(right)
        }
        compact(none)
      }
    }

    private func sample(
      _ kind: FeedTimerKind?, minutes: Int, side: Side? = nil, switched: Bool = false
    ) -> FeedTimerFace {
      let start = Date.now.addingTimeInterval(-Double(minutes * 60 + 5))
      return FeedTimerFace(
        sessionID: kind == .nursing
          ? "00000000-0000-4000-8000-000000000001" : "00000000-0000-4000-8000-000000000002",
        kind: kind,
        state: .init(
          startedAtMs: Int(start.timeIntervalSince1970 * 1_000), endedAtMs: nil, side: side),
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
