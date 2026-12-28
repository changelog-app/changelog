import ActivityKit
import SwiftUI
import WidgetKit

struct FeedTimerLiveActivity: Widget {
  var kindForSession: @Sendable (String) -> FeedTimerKind? = {
    FeedTimerKindCache.resolve(identifier: $0)
  }

  private func face(_ context: ActivityViewContext<FeedTimerAttributes>) -> FeedTimerFace {
    let id = context.attributes.sessionID
    return FeedTimerFace(
      sessionID: id, kind: kindForSession(id), state: context.state,
      switched: FeedTimerFormat(state: context.state).confirmsSwitch(isStale: context.isStale))
  }

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: FeedTimerAttributes.self) { context in
      face(context).card(expanded: false)
        .widgetURL(CareWidgetFile.todayURL)
    } dynamicIsland: { context in
      let timer = face(context)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) {
          timer.card(expanded: true)
        }
      } compactLeading: {
        timer.compactLeading
      } compactTrailing: {
        timer.compactTrailing
      } minimal: {
        timer.minimal
      }
      .keylineTint(PebblePalette.dark.timer)
      .widgetURL(CareWidgetFile.todayURL)
    }
  }
}

#if DEBUG
  private enum TimerSample {
    static let attributes = FeedTimerAttributes(
      sessionID: "00000000-0000-4000-8000-000000000001",
      byID: "00000000-0000-4000-8000-000000000002")
    static var running: FeedTimerAttributes.ContentState {
      .init(
        startedAtMs: Int(Date.now.addingTimeInterval(-642).timeIntervalSince1970 * 1_000),
        endedAtMs: nil)
    }
  }

  #Preview("Nursing", as: .content, using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in .nursing })
  } contentStates: {
    TimerSample.running
  }

  #Preview("Expanded", as: .dynamicIsland(.expanded), using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in .nursing })
  } contentStates: {
    TimerSample.running
  }

  #Preview("Before sync", as: .dynamicIsland(.compact), using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in nil })
  } contentStates: {
    TimerSample.running
  }
#endif
