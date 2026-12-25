import ActivityKit
import SwiftUI
import WidgetKit

struct FeedTimerLiveActivity: Widget {
  var kindForSession: @Sendable (String) -> FeedTimerKind? = {
    FeedTimerKindCache.resolve(identifier: $0)
  }

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: FeedTimerAttributes.self) { context in
      FeedTimerCard(
        kind: kindForSession(context.attributes.sessionID),
        elapsed: ElapsedTimer(state: context.state)
      )
      .widgetURL(CareWidgetFile.todayURL)
    } dynamicIsland: { context in
      let kind = kindForSession(context.attributes.sessionID)
      let elapsed = ElapsedTimer(state: context.state)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) {
          FeedTimerIslandFace(kind: kind, elapsed: elapsed, region: .expanded)
        }
      } compactLeading: {
        FeedTimerIslandFace(kind: kind, elapsed: elapsed, region: .leading)
      } compactTrailing: {
        FeedTimerIslandFace(kind: kind, elapsed: elapsed, region: .trailing)
      } minimal: {
        FeedTimerIslandFace(kind: kind, elapsed: elapsed, region: .minimal)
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

  #Preview("Feeding", as: .content, using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in .nursing })
  } contentStates: {
    TimerSample.running
  }

  #Preview("Pumping", as: .dynamicIsland(.expanded), using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in .pumping })
  } contentStates: {
    TimerSample.running
  }

  #Preview("Before sync", as: .dynamicIsland(.compact), using: TimerSample.attributes) {
    FeedTimerLiveActivity(kindForSession: { _ in nil })
  } contentStates: {
    TimerSample.running
  }
#endif
