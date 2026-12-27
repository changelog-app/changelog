import AppIntents
import Core
import SwiftUI
import WidgetKit

struct FeedTimerFormat {
  let state: FeedTimerAttributes.ContentState

  var start: Date { Date(timeIntervalSince1970: Double(state.startedAtMs) / 1_000) }

  func confirmsSwitch(isStale: Bool, now: Date = .now) -> Bool {
    isStale && state.endedAtMs == nil && now.timeIntervalSince(start) < 3 * 60 * 60
  }

  static func style(spoken: Bool) -> Duration.UnitsFormatStyle {
    .units(
      allowed: [.hours, .minutes], width: spoken ? .wide : .narrow,
      fractionalPart: .hide(rounded: .towardZero))
  }

  var frozen: Duration? {
    state.endedAtMs.map { .milliseconds(max($0, state.startedAtMs) - state.startedAtMs) }
  }

  func text(spoken: Bool = false) -> Text {
    let style = Self.style(spoken: spoken)
    // On the Lock Screen and Island iOS drops the weight inside `Font.system(style, weight:)`. It keeps the text's own.
    if let frozen {
      return Text(frozen, format: style).bold()
    }
    // SpringBoard decodes system format styles, not extension-defined formatters.
    return Text(.durationOffset(to: start), format: style).bold()
  }
}

extension Side? {
  /// The only source of this title: timer card, Today, Timeline and Shortcuts.
  var nursingTitle: String {
    switch self {
    case .left: String(localized: "Nursing, left side")
    case .right: String(localized: "Nursing, right side")
    case .both: String(localized: "Nursing, both sides")
    case nil: String(localized: "Nursing")
    }
  }
}

extension FeedTimerKind {
  fileprivate var stopLabel: LocalizedStringKey {
    self == .nursing ? "Stop nursing" : "Stop pumping"
  }
}

@MainActor
struct FeedTimerFace {
  let sessionID: String
  let kind: FeedTimerKind?
  let state: FeedTimerAttributes.ContentState
  var switched = false

  var elapsed: FeedTimerFormat { FeedTimerFormat(state: state) }

  private var side: Side? { kind == .nursing ? state.side : nil }

  var title: String {
    switch kind {
    case .nursing: side.nursingTitle
    case .pumping: "Pumping"
    case nil: "Elapsed time"
    }
  }

  func card(expanded: Bool) -> some View {
    FeedTimerCard(face: self, expanded: expanded)
  }

  @ViewBuilder var compactLeading: some View {
    if let kind {
      glyph(kind, palette: .dark, size: 21)
        .accessibilityHidden(true)
    }
  }

  var compactTrailing: some View {
    elapsed.text()
      .font(.system(.footnote, design: .rounded, weight: .bold))
      .foregroundStyle(PebblePalette.dark.timer)
      .monospacedDigit()
      .lineLimit(1)
      .widgetShrink(to: 0, .footnote)
      .widgetLayoutMark(.text, "time")
      .frame(maxWidth: 58)
      .accessibilityLabel(Text(title))
      .accessibilityValue(elapsed.text(spoken: true))
      .privacySensitive()
  }

  @ViewBuilder var minimal: some View {
    if let kind {
      glyph(kind, palette: .dark, size: 21)
        .accessibilityLabel(Text(title))
        .accessibilityValue(elapsed.text(spoken: true))
    } else {
      compactTrailing
    }
  }

  func glyphName(_ kind: FeedTimerKind) -> String {
    kind == .pumping ? "glyph-pump" : side == nil ? "circle" : CareGlyph.nursing(side)
  }

  fileprivate func glyph(
    _ kind: FeedTimerKind, palette: PebblePalette, size: CGFloat
  ) -> some View {
    let name = glyphName(kind)
    let symbol = name.hasPrefix("circle")
    // The half circles have 19 pt of ink on a 24 pt canvas. Symbols fill theirs.
    let ink = symbol ? size * 19 / 24 : size
    return (symbol ? Image(systemName: name) : Image(name, bundle: CareGlyph.assetBundle))
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .frame(width: ink, height: ink)
      .frame(width: size, height: size)
      .widgetLayoutMark(.obstacle, "kind glyph")
      .foregroundStyle(palette.chipGlyph)
      .privacySensitive()
  }
}

private struct FeedTimerCard: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var typeSize
  let face: FeedTimerFace
  let expanded: Bool

  private var palette: PebblePalette { expanded || colorScheme == .dark ? .dark : .light }
  private var large: Bool { typeSize.isAccessibilitySize }
  /// Kept free beside the title. Text stops growing at the first accessibility size.
  private var timeWidth: CGFloat { large ? 124 : 104 }

  var body: some View {
    Group {
      if face.kind == .nursing && face.state.endedAtMs == nil {
        VStack(spacing: 12) {
          summary
          HStack(spacing: 10) {
            switchSide
            stop(.nursing)
          }
        }
      } else if face.kind == .pumping && face.state.endedAtMs == nil {
        HStack(spacing: 10) {
          summary
          stop(.pumping)
        }
      } else {
        summary
      }
    }
    .font(.system(.headline, design: .rounded))
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .lineLimit(1)
    .minimumScaleFactor(0.55)
    .padding(.horizontal, expanded ? 0 : large ? 12 : 16)
    .padding(.vertical, expanded ? 0 : large ? 12 : 14)
    .activityBackgroundTint(expanded ? .black : palette.surfaceRaised)
  }

  private var summary: some View {
    HStack(spacing: 10) {
      if let kind = face.kind {
        face.glyph(kind, palette: palette, size: 24)
          .frame(width: 36, height: 36)
          .widgetLayoutMark(.container)
          .background(expanded ? Color.clear : palette.chipFill, in: Circle())
          .accessibilityHidden(true)
        if kind == .pumping {
          VStack(alignment: .leading, spacing: 0) {
            Text(face.title).foregroundStyle(palette.textPrimary)
              .widgetLayoutMark(.text, "kind label")
            time
          }
        } else {
          // One line, or "Nursing," above "left side".
          Text(face.title.replacing(" side", with: "\u{A0}side"))
            .foregroundStyle(palette.textPrimary)
            .lineLimit(2)
            .widgetLayoutMark(.text, "kind label")
            .layoutPriority(1)
          Spacer(minLength: 0)
          // A ticking text takes the rest of the row there, so align inside it.
          time.multilineTextAlignment(.trailing)
            .frame(minWidth: timeWidth, alignment: .trailing)
        }
      } else {
        time.multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity, alignment: face.kind == nil ? .center : .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(face.title))
    .accessibilityValue(face.elapsed.text(spoken: true))
    .accessibilityIdentifier(expanded ? "feedTimerExpanded" : "feedTimerLockScreen")
    .privacySensitive()
  }

  private var time: some View {
    face.elapsed.text()
      .font(.system(.title, design: .rounded, weight: .bold))
      .foregroundStyle(palette.timer)
      .monospacedDigit()
      .widgetLayoutMark(.text, "time")
  }

  @ViewBuilder private var switchSide: some View {
    if face.switched {
      switchLabel
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feedTimerSwitched")
    } else {
      Button(intent: SwitchFeedSideIntent(sessionID: face.sessionID)) {
        switchLabel
      }
      .buttonStyle(.plain)
    }
  }

  private var switchLabel: some View {
    HStack(spacing: 6) {
      if face.switched {
        Image(systemName: "checkmark").widgetLayoutMark(.obstacle, "checkmark")
          .accessibilityHidden(true)
      }
      Text(face.switched ? "Switched" : "Switch side")
        .widgetLayoutMark(.text, "switch label")
    }
    .foregroundStyle(palette.chipGlyph)
    .padding(.horizontal, 14)
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: large ? 56 : 46)
    .widgetLayoutMark(.container)
    .background(palette.chipFill, in: Capsule())
    .privacySensitive()
  }

  private func stop(_ kind: FeedTimerKind) -> some View {
    Button(intent: StopFeedTimerIntent(sessionID: face.sessionID)) {
      HStack(spacing: large ? 6 : 10) {
        RoundedRectangle(cornerRadius: 3).frame(width: 12, height: 12)
          .widgetLayoutMark(.obstacle, "stop glyph")
        Text("Stop").widgetLayoutMark(.text, "stop label")
      }
      .foregroundStyle(palette.stopLabel)
      .padding(.horizontal, 14)
      .frame(width: large ? 112 : 128)
      .frame(minHeight: large ? 56 : 46)
      .widgetLayoutMark(.container)
      .background(palette.stopFill, in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(kind.stopLabel))
    .privacySensitive()
  }
}
