import ActivityKit
import Core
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
          VStack(alignment: .leading, spacing: 2) {
            if let kind {
              Text(kind.label).font(.headline)
            }
            elapsed.font(.title2.bold()).foregroundStyle(PebblePalette.dark.timer)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("feedTimerExpanded")
          .privacySensitive()
        }
      } compactLeading: {
        if let kind { KindGlyph(kind: kind) }
      } compactTrailing: {
        elapsed.font(.caption2).frame(maxWidth: 58)
      } minimal: {
        if let kind {
          KindGlyph(kind: kind).accessibilityValue(elapsed.spokenText)
        } else {
          elapsed.font(.caption2).minimumScaleFactor(0.65)
        }
      }
      .keylineTint(PebblePalette.dark.timer)
      .widgetURL(CareWidgetFile.todayURL)
    }
  }
}

extension FeedTimerKind {
  fileprivate var label: LocalizedStringKey { self == .nursing ? "Feeding" : "Pumping" }
  fileprivate var glyph: String { self == .nursing ? "glyph-nurse" : "glyph-pump" }
}

private struct KindGlyph: View {
  let kind: FeedTimerKind

  var body: some View {
    Image(kind.glyph)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .foregroundStyle(PebblePalette.dark.chipGlyph)
      .accessibilityLabel(Text(kind.label))
      .privacySensitive()
  }
}

private struct ElapsedTimer: View {
  let state: FeedTimerAttributes.ContentState

  private var start: Date {
    Date(timeIntervalSince1970: Double(state.startedAtMs) / 1_000)
  }

  private var stoppedSeconds: TimeInterval? {
    state.endedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1_000).timeIntervalSince(start) }
  }

  private var text: Text {
    if let stoppedSeconds { return Text(DurationText.compact(seconds: stoppedSeconds)) }
    // The system can tick this timer while the app and widget extension are suspended.
    return Text(timerInterval: start...max(start, .distantFuture), countsDown: false)
  }

  var spokenText: Text {
    if let stoppedSeconds { return Text(DurationText.spoken(seconds: stoppedSeconds)) }
    return Text(.currentDate, format: .offset(to: start, allowedFields: [.hour, .minute]))
  }

  var body: some View {
    text
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.65)
      .accessibilityLabel("Elapsed time")
      .accessibilityValue(spokenText)
      .privacySensitive()
  }
}

private struct FeedTimerCard: View {
  @Environment(\.colorScheme) private var colorScheme
  let kind: FeedTimerKind?
  let elapsed: ElapsedTimer
  private var palette: PebblePalette { colorScheme == .dark ? .dark : .light }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let kind {
        Text(kind.label).font(.headline).foregroundStyle(palette.textPrimary)
      }
      elapsed.font(.title.bold()).foregroundStyle(palette.timer)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("feedTimerLockScreen")
    .privacySensitive()
    .activityBackgroundTint(palette.surfaceRaised)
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
