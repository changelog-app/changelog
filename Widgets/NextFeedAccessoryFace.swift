import SwiftUI
import WidgetKit

struct NextFeedAccessoryFace: View {
  enum State: Equatable {
    case unavailable, practice
    case running(Date)
    case around(Date)
    case none

    init(content: CareWidgetContent) {
      self.init(
        unavailable: content.unavailable, practice: content.practice,
        running: content.snapshot?.runningFeedStart, estimate: content.snapshot?.nextFeedAround)
    }

    init(unavailable: Bool = false, practice: Bool = false, running: Date?, estimate: Date?) {
      if unavailable {
        self = .unavailable
      } else if practice {
        self = .practice
      } else if let running {
        self = .running(running)
      } else if let estimate {
        self = .around(estimate)
      } else {
        self = .none
      }
    }

    var inlineText: String {
      switch self {
      case .around(let estimate): "around \(estimate.formatted(.dateTime.hour().minute()))"
      case .practice: "Practice · no estimate"
      case .unavailable: "Unavailable"
      case .none: "no estimate"
      case .running: ""  // Last feed renders the running state.
      }
    }
  }

  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily

  var state: State { State(content: content) }
  private var lastFeedFace: CareAccessoryFace {
    CareAccessoryFace(kind: .feed, content: content, now: now, family: family)
  }

  var accessibilitySummary: String {
    switch state {
    case .running: lastFeedFace.accessibilitySummary
    case .around: "Next feed estimate: \(state.inlineText)."
    case .none: "No next feed estimate."
    case .practice: "Practice. No next feed estimate."
    case .unavailable: "Next feed estimate, Unavailable."
    }
  }

  var body: some View {
    if case .running = state {
      lastFeedFace
    } else {
      ZStack {
        if family == .accessoryInline {
          Label {
            Text(state.inlineText).visualOnly()
          } icon: {
            Image("glyph-estimate-lock").visualOnly()
          }
        } else {
          AccessoryWidgetBackground()
          Circle()
            .strokeBorder(style: StrokeStyle(lineWidth: 1.6, dash: [3.4, 2.6]))
            .foregroundStyle(.secondary)
            .opacity(state == .none ? 0.5 : 1)
            .padding(3)
            .accessibilityHidden(true)
          circularContent()
        }
      }
      .foregroundStyle(.primary)
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
      .carePrivacy(family)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilitySummary)
    }
  }

  func circularContent() -> some View {
    Group {
      if case .around(let estimate) = state {
        let clock = estimate.formatted(.dateTime.hour().minute().attributed)
        let period = clock.runs.first(where: { $0.dateField == .amPM }).map {
          String(clock[$0.range].characters)
        }
        let time = clock.runs.filter { $0.dateField != .amPM }.map {
          String(clock[$0.range].characters)
        }.joined().trimmingCharacters(in: .whitespaces)
        ViewThatFits {
          clockStack(time: time, period: period, compact: false)
          clockStack(time: time, period: period, compact: true)
          clockStack(time: time, period: nil, compact: true)
        }
        .padding(6)
      } else {
        Text(state == .practice ? "Practice" : state == .none ? "No estimate" : "Unavailable")
          .font(.system(.caption2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.65)
          .padding(8)
          .visualOnly()
      }
    }
    .accessibilityHidden(true)
  }

  func clockStack(time: String, period: String?, compact: Bool) -> some View {
    ClockStack(time: time, period: period, compact: compact)
  }

  private struct ClockStack: View {
    @ScaledMetric(relativeTo: .title3) private var clockSize = 19.0
    let time: String
    let period: String?
    let compact: Bool

    var body: some View {
      let size = compact ? min(clockSize, 19) : clockSize
      let captionLimit: CGFloat = compact ? 9.5 : .infinity
      VStack(spacing: 0) {
        CareAccessoryCaption(text: "around", maximumSize: captionLimit)
        Text(time)
          .font(.system(size: size, weight: .bold, design: .rounded))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.65)
          .visualOnly()
        if let period {
          CareAccessoryCaption(text: period, maximumSize: captionLimit)
        }
      }
    }
  }
}
