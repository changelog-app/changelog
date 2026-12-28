import AppIntents
import Core
import SwiftUI
import WidgetKit

struct QuickLogFace: View {
  private typealias Style = Pebble.QuickLogWidget
  static let labelMinimumScale: CGFloat = 0.65
  static let compactIdleGlyph: CGFloat = 14
  private let gap = Pebble.Widget.buttonGap
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  var preferences = LogButtonDefaults.current
  var slots: [QuickLogWidgetLayout.Slot] = []
  var standby = false
  var confirmation: QuickLogConfirmation?

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.redactionReasons) private var redaction

  private var small: Bool { family == .systemSmall }
  private var opensApp: Bool { content.quickLogOverride != nil }
  private var timesOnly: Bool { standby || !showsBackground || content.practice }
  private var snapshot: WidgetSnapshot? { content.snapshot }
  private var nursing: Date? { snapshot?.runningFeedStart }
  private var pumping: Date? { snapshot?.runningPumpStart }
  private var hidden: Bool { redaction.contains(.privacy) }

  var body: some View {
    let rows = Self.layout(
      preferences, slots: slots, small: small, nursing: nursing != nil, pumping: pumping != nil,
      hidden: hidden)
    VStack(alignment: .leading, spacing: small ? 0 : gap) {
      if opensApp {
        modeLabel.padding(.bottom, small ? Pebble.Widget.tight : 0)
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
        HStack(spacing: gap) {
          ForEach(row, id: \.self, content: tile)
        }
        .padding(.top, small && index > 0 ? gap : 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .buttonStyle(.plain)
    .fontDesign(.rounded)
    .monospacedDigit()
    .foregroundStyle(palette.textPrimary)
    .dynamicTypeSize(...Pebble.Widget.dynamicTypeCap)
    .lineLimit(1)
    .minimumScaleFactor(Self.labelMinimumScale)
  }

  var modeLabel: some View {
    HStack(spacing: gap) {
      if content.practice { practice }
      if content.unavailable {
        Text("Unavailable").font(.caption).widgetLayoutMark(.text, "unavailable")
      }
    }
    .widgetShrink(to: small ? 0.55 : Self.labelMinimumScale, .caption1)
    .frame(height: 18)
  }

  private var practice: some View {
    Text(content.modeLabel).font(.caption.weight(.semibold))
      .widgetLayoutMark(.text, "mode")
      .padding(.horizontal, 6).frame(height: 18)
      .widgetLayoutMark(.container)
      .background(mode == .accented ? Color.primary.opacity(0.16) : palette.chipFill, in: Capsule())
  }

  private var nursingButton: some View {
    button(
      nursing == nil || hidden ? "Nursing" : "Stop nursing", glyph: "glyph-nurse",
      speech: nursing == nil ? "Start nursing" : "Stop nursing", action: action(.nursing),
      start: nursing
    )
    .quickLogTimerKey(hidden: hidden)
  }

  @ViewBuilder private func tile(_ tile: QuickLogWidgetLayout.Tile) -> some View {
    switch tile {
    case .bottle: button("Bottle", glyph: "glyph-bottle", speech: "Log bottle", action: nil)
    case .wet: button("Wet", glyph: "glyph-wet", speech: "Log wet diaper", action: action(.wet))
    case .dirty:
      button("Dirty", glyph: "glyph-dirty", speech: "Log dirty diaper", action: action(.dirty))
    case .mixed:
      button("Mixed", glyph: "glyph-mixed", speech: "Log mixed diaper", action: action(.mixed))
    case .nursing: nursingButton
    case .pump:
      button(
        pumping == nil || hidden ? "Pump" : "Stop pumping", glyph: "glyph-pump",
        speech: pumping == nil ? "Start pumping" : "Stop pumping", action: action(.pump),
        start: pumping
      )
      .quickLogTimerKey(hidden: hidden)
    }
  }

  @ViewBuilder private func button(
    _ title: String, glyph: String, speech: String, action: QuickLogAction?, start: Date? = nil
  ) -> some View {
    let count = loggedCount(action)
    let logged = count == 1 ? "Logged" : "Logged \(count)"
    let label = buttonLabel(count > 0 ? logged : title, glyph: glyph, start: start)
    let name = buttonName(title, action: action, speech: speech, start: start)
    Group {
      #if WIDGET_EXTENSION
        if let intent = content.quickLogOverride {
          Button(intent: intent) { label }
        } else if let action {
          Button(intent: QuickLogIntent(action: action)) { label }
        } else {
          Button(intent: LogLastBottleIntent()) { label }
        }
      #else
        // Synthetic screenshot faces must never run an intent.
        Button(action: {}, label: { label })
      #endif
    }
    .accessibilityLabel(name)
    .accessibilityValue(count > 0 ? (count == 2 ? "Logged twice" : logged) : "")
    .accessibilityHint(
      action == nil && !opensApp
        ? "Repeats the last amount and milk type. If there’s no previous bottle, opens Changelog."
        : "")
  }

  private func loggedCount(_ action: QuickLogAction?) -> Int {
    guard let confirmation, !opensApp, family == .systemSmall || family == .systemMedium else {
      return 0
    }
    let key: QuickLogConfirmation.Action
    switch action {
    case nil: key = .bottle
    case .wet: key = .wet
    case .dirty: key = .dirty
    case .mixed: key = .mixed
    default: return 0
    }
    return confirmation.count(
      for: key, at: now, redacted: !redaction.isEmpty, showsBackground: !timesOnly)
  }
}

extension View {
  /// Hidden details already draw this key neutral. `privacySensitive` there too would cover it with gray boxes and
  /// leave a second button for VoiceOver.
  fileprivate func quickLogTimerKey(hidden: Bool) -> some View {
    invalidatableContent().privacySensitive(!hidden)
  }
}

extension QuickLogFace {
  /// Owner decision on #626 (comment 8007997333): while iOS hides details, the chosen idle keys in
  /// their usual order, Edit Widget slots included (#605). Never add an omitted timer or displace a
  /// key; an omitted timer stops in the app.
  static func layout(
    _ preferences: LogButtonPreferences, slots: [QuickLogWidgetLayout.Slot] = [], small: Bool,
    nursing: Bool, pumping: Bool, hidden: Bool
  ) -> [[QuickLogWidgetLayout.Tile]] {
    QuickLogWidgetLayout(
      preferences: preferences, slots: slots, small: small, nursing: nursing && !hidden,
      pumping: pumping && !hidden
    ).rows
  }

  /// The intent a key runs. It follows the real timers, also when the placeholder draws them idle.
  static func action(
    _ tile: QuickLogWidgetLayout.Tile, nursing: Bool, pumping: Bool
  ) -> QuickLogAction? {
    switch tile {
    case .bottle: nil
    case .wet: .wet
    case .dirty: .dirty
    case .mixed: .mixed
    case .nursing: nursing ? .stopNursing : .startNursing
    case .pump: pumping ? .stopPumping : .startPumping
    }
  }

  /// VoiceOver name of a timer key while details are hidden: its kind only, never start, stop or time.
  static func hiddenName(_ action: QuickLogAction?) -> String? {
    switch action {
    case .startNursing, .stopNursing: "Nursing"
    case .startPumping, .stopPumping: "Pump"
    default: nil
    }
  }

  private func action(_ tile: QuickLogWidgetLayout.Tile) -> QuickLogAction? {
    Self.action(tile, nursing: nursing != nil, pumping: pumping != nil)
  }

  private func buttonName(
    _ title: String, action: QuickLogAction?, speech: String, start: Date?
  ) -> String {
    if hidden, let neutral = Self.hiddenName(action) {
      return opensApp ? "Open Changelog, \(neutral)" : neutral
    }
    if opensApp { return "Open Changelog, \(title)" }
    guard let start else { return speech }
    return "\(speech), \(MinuteText.spokenElapsed(start, now: now))"
  }

  private func buttonLabel(_ title: String, glyph: String, start running: Date?) -> some View {
    let start = hidden ? nil : running
    let stop = start != nil
    let key = "\(title) \(glyph)"
    let image = CareGlyph(name: glyph, size: small && !stop ? Style.smallGlyph : Style.mediumGlyph)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
      .widgetLayoutMark(.obstacle, "\(key) key glyph")
    let compact = idleGlyph(glyph, size: Self.compactIdleGlyph)
      .widgetLayoutMark(.obstacle, "\(key) key glyph")
    return Group {
      if small {
        Group {
          if let start {
            VStack(spacing: 0) {
              image
              Text("Stop").widgetLayoutMark(.text, "\(key) key label")
              ViewThatFits(in: .horizontal) {
                Text(MinuteText.elapsed(start, now: now))
                Text(DayLineWindow.hero(since: start, now: now, running: true))
                  .widgetShrink(to: 0.6, .caption1)
              }
              .widgetLayoutMark(.text, "\(key) key timer")
            }
          } else {
            ViewThatFits(in: .vertical) {
              smallIdleLabel(title, glyph: image)
              smallIdleLabel(title, glyph: compact)
            }
            .widgetLayoutMark(.text, "\(key) key label")
          }
        }
        .font(.caption.weight(.semibold))
        .frame(idealHeight: Style.smallTile, maxHeight: .infinity)
      } else if let start {
        Self.mediumStopLabel(MinuteText.elapsed(start, now: now), glyph: image, key: key)
          .frame(maxHeight: .infinity)
      } else {
        ViewThatFits(in: .vertical) {
          Self.mediumIdleLabel(title, glyph: image, compact: false)
          Self.mediumIdleLabel(title, glyph: compact, compact: true)
        }
        .widgetLayoutMark(.text, "\(key) key label")
        .frame(maxHeight: .infinity)
      }
    }
    .padding(.horizontal, Pebble.Widget.tight)
    .frame(maxWidth: .infinity)
    .foregroundStyle(stop ? palette.stopLabel : palette.logButtonLabel)
    .widgetLayoutMark(.container)
    .background { surface(stop: stop) }
    .contentShape(Rectangle())
  }
}

extension QuickLogFace {
  static func mediumIdleLabel(_ title: String, glyph: some View, compact: Bool) -> some View {
    VStack(spacing: Pebble.Widget.tight) {
      glyph
      Text(title)
    }
    .font((compact ? Font.caption : .subheadline).weight(.semibold))
  }

  static func mediumStopLabel(
    _ elapsed: String, glyph: some View, key: String = "Stop"
  ) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: Pebble.Widget.tight) {
        glyph
        Text("Stop").widgetLayoutMark(.text, "\(key) key label")
      }
      Text(elapsed).widgetLayoutMark(.text, "\(key) key timer")
    }
    .font(.caption.weight(.semibold))
  }

  private func smallIdleLabel(_ title: String, glyph: some View) -> some View {
    VStack(spacing: Pebble.Widget.tight) {
      glyph
      Text(title).widgetShrink(to: 0.55, .caption1)
    }
  }

  private func idleGlyph(_ name: String, size: CGFloat) -> some View {
    CareGlyph(name: name, size: size).foregroundStyle(palette.logButtonGlyph)
  }

  private func surface(stop: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: small ? Style.smallRadius : Style.mediumRadius)
    let idleFill = showsBackground && !standby ? palette.surfaceRecessed : palette.logButtonFill
    let fill = stop ? palette.stopFill : idleFill
    return shape.fill(mode == .accented ? Color.primary.opacity(0.16) : fill)
      .overlay {
        if contrast == .increased || (palette.clay && !stop) {
          shape.strokeBorder(palette.estimateOutline(for: contrast), lineWidth: 1)
        }
      }
      .widgetAccentable(stop)
  }
}
