import AppIntents
import Core
import SwiftUI
import WidgetKit

struct QuickLogFace: View {
  private typealias Style = Pebble.QuickLogWidget
  private let gap = Pebble.Widget.buttonGap
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  var preferences = LogButtonDefaults.current
  var slots: [QuickLogWidgetLayout.Slot] = []

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.redactionReasons) private var redaction
  @Environment(\.locale) private var locale

  private var small: Bool { family == .systemSmall }
  private var opensApp: Bool { content.quickLogOverride != nil }
  private var timesOnly: Bool { !showsBackground || content.practice }
  private var snapshot: WidgetSnapshot? { content.snapshot }
  private var nursing: Date? { snapshot?.runningFeedStart }
  private var pumping: Date? { snapshot?.runningPumpStart }
  private var side: Side? { timesOnly ? nil : snapshot?.runningFeedSide }
  private var hidden: Bool { redaction.contains(.privacy) }

  var body: some View {
    let rows = Self.layout(
      preferences, slots: slots, small: small, nursing: nursing != nil, pumping: pumping != nil,
      hidden: hidden)
    GeometryReader { geometry in
      let mediumHeight = max(
        0,
        min(
          Style.mediumHeight,
          (geometry.size.height - Style.statusHeight) / CGFloat(max(1, rows.count)) - gap))
      keys(rows, width: geometry.size.width, mediumHeight: mediumHeight)
    }
  }

  private func keys(
    _ rows: [[QuickLogWidgetLayout.Tile]], width: CGFloat, mediumHeight: CGFloat
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if small {
        if opensApp {
          HStack(spacing: gap) {
            if content.practice { practice }
            if content.unavailable {
              Text("Unavailable").font(.caption).widgetLayoutMark(.text, "unavailable")
            }
          }
          .padding(.bottom, Pebble.Widget.tight)
        }
      } else {
        header.invalidatableContent()
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
        let tileWidth = floor(max(0, width - gap * CGFloat(row.count - 1)) / CGFloat(row.count))
        if !small { Spacer(minLength: gap) }
        HStack(spacing: gap) {
          ForEach(row, id: \.self) { key in
            tile(key).frame(width: small ? nil : tileWidth)
          }
        }
        .frame(height: small ? nil : mediumHeight)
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
    .minimumScaleFactor(0.55)
  }

  private var practice: some View {
    Text(content.modeLabel).font(.caption.weight(.semibold))
      .widgetLayoutMark(.text, "mode")
      .padding(.horizontal, 6).frame(height: 18)
      .widgetLayoutMark(.container)
      .background(mode == .accented ? Color.primary.opacity(0.16) : palette.chipFill, in: Capsule())
  }

  private var header: some View {
    let width = Pebble.WidgetDayLine.quickLog.width
    let marks = snapshot?.visibleMarks(now: now, quickLog: true) ?? []
    let last = snapshot?.lastFeedStart
    let empty = nursing == nil && pumping == nil && last == nil && snapshot?.lastDiaper == nil
    return HStack(spacing: gap) {
      if content.practice {
        practice
      } else {
        CareDayLine(
          now: now, family: family, palette: palette, marks: marks, running: nursing,
          side: side,
          estimate: timesOnly ? nil : snapshot?.visibleEstimate(now: now, quickLog: true),
          timesOnly: timesOnly, axisOnly: empty, summary: summary(marks), quickLog: true
        )
        .frame(minWidth: width / 2, maxWidth: width)
        .widgetLayoutMark(.region, "day line")
      }
      Spacer(minLength: 0)
      if !hidden {
        Group {
          if content.unavailable {
            Text("Unavailable")
              .widgetLayoutMark(.text, "unavailable")
          } else if nursing != nil || pumping != nil {
            HStack(spacing: gap) {
              if let nursing { timer(nursing, glyph: CareGlyph.nursing(side), name: "Nursing") }
              if let pumping { timer(pumping, glyph: "glyph-pump", name: "Pumping") }
            }
          } else if let last {
            HStack(spacing: 4) {
              Text("Last feed").foregroundStyle(palette.textSecondary)
                .widgetLayoutMark(.text, "last feed label")
              Text(MinuteText.ago(last, now: now)).bold()
                .widgetLayoutMark(.text, "last feed time")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last feed, \(MinuteText.spoken(last, now: now))")
          } else {
            Text(empty ? "No entries yet." : "Last feed not logged")
              .widgetLayoutMark(.text, empty ? "empty" : "missing feed")
          }
        }
        .font(.footnote.weight(.medium))
        .privacySensitive()
        .layoutPriority(1)
      }
    }
    .frame(height: Style.statusHeight)
    .layoutPriority(1)
  }

  private func timer(_ start: Date, glyph: String, name: String) -> some View {
    HStack(spacing: 4) {
      CareGlyph(name: glyph, size: 14).foregroundStyle(palette.runBar)
        .widgetLayoutMark(.obstacle, "\(name) timer glyph")
      Text(MinuteText.elapsed(start, now: now)).bold().foregroundStyle(palette.timer)
        .minimumScaleFactor(0.45)
        .widgetLayoutMark(.text, "\(name) timer")
    }
    .widgetAccentable()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(name), \(MinuteText.spokenElapsed(start, now: now)) elapsed")
  }

  private var nursingButton: some View {
    button(
      nursing == nil || hidden ? "Nursing" : "Stop nursing", glyph: "glyph-nurse",
      speech: nursing == nil ? "Start nursing" : "Stop nursing", action: action(.nursing),
      start: nursing
    )
    .invalidatableContent()
    .privacySensitive()
  }

  @ViewBuilder private func tile(_ tile: QuickLogWidgetLayout.Tile) -> some View {
    switch tile {
    case .bottle: button("Bottle", glyph: "glyph-bottle", speech: "Log bottle", action: nil)
    case .wet: button("Wet", glyph: "glyph-wet", speech: "Log wet diaper", action: action(.wet))
    case .dirty:
      button("Dirty", glyph: "glyph-dirty", speech: "Log dirty diaper", action: action(.dirty))
    case .nursing: nursingButton
    case .pump:
      button(
        pumping == nil || hidden ? "Pump" : "Stop pumping", glyph: "glyph-pump",
        speech: pumping == nil ? "Start pumping" : "Stop pumping", action: action(.pump),
        start: pumping
      )
      .invalidatableContent()
      .privacySensitive()
    }
  }

  @ViewBuilder private func button(
    _ title: String, glyph: String, speech: String, action: QuickLogAction?, start: Date? = nil
  ) -> some View {
    let label = buttonLabel(title, glyph: glyph, start: start)
    let name = buttonName(title, action: action, speech: speech, start: start)
    Group {
      #if WIDGET_EXTENSION
        if let intent = content.quickLogOverride {
          Button(intent: intent) { label }
        } else if let action {
          Button(intent: QuickLogIntent(action: action)) { label }
        } else {
          Button(intent: OpenBottleSheetIntent()) { label }
        }
      #else
        // Synthetic screenshot faces must never run an intent.
        Button(action: {}, label: { label })
      #endif
    }
    .accessibilityLabel(name)
    .accessibilityHint(action == nil && !opensApp ? "Opens Changelog to enter the amount" : "")
  }
}

extension QuickLogFace {
  /// Owner decision on #626 (comment 8007997333): while iOS hides details, the chosen idle keys in
  /// their usual order, Edit Widget slots included (#605). Never add an omitted timer or displace a
  /// key; an omitted timer stops in the app. Normal layouts keep running keys first.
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
    let image = CareGlyph(name: glyph, size: small && !stop ? Style.smallGlyph : Style.mediumGlyph)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
      .widgetLayoutMark(.obstacle, "\(title) key glyph")
    return Group {
      if small {
        VStack(spacing: stop ? 0 : Pebble.Widget.tight) {
          image
          if let start {
            Text("Stop").widgetLayoutMark(.text, "\(title) key label")
            ViewThatFits(in: .horizontal) {
              Text(MinuteText.elapsed(start, now: now))
              Text(DayLineWindow.hero(since: start, now: now, running: true))
                .minimumScaleFactor(0.5)
            }
            .widgetLayoutMark(.text, "\(title) key timer")
          } else {
            Text(title).widgetLayoutMark(.text, "\(title) key label")
          }
        }
        .font(.caption.weight(.semibold))
        .frame(idealHeight: Style.smallTile, maxHeight: .infinity)
      } else {
        HStack(spacing: stop ? Pebble.Widget.tight : gap) {
          image
          Group {
            if stop {
              ViewThatFits(in: .horizontal) {
                Text(title).fixedSize(horizontal: true, vertical: false)
                Text("Stop").minimumScaleFactor(0.45)
              }
            } else {
              Text(title).minimumScaleFactor(0.45)
            }
          }
          .widgetLayoutMark(.text, "\(title) key label")
        }
        .font(.subheadline.weight(.semibold))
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

  private func surface(stop: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: small ? Style.smallRadius : Style.mediumRadius)
    let idleFill = showsBackground ? palette.surfaceRecessed : palette.logButtonFill
    let fill = stop ? palette.stopFill : idleFill
    return shape.fill(mode == .accented ? Color.primary.opacity(0.16) : fill)
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(palette.estimateOutline(for: contrast), lineWidth: 1)
        }
      }
      .widgetAccentable(stop)
  }

  private func summary(_ marks: [WidgetSnapshot.Mark]) -> String {
    let diapers = marks.count { $0.kind == .diaper }
    let feeds = marks.count - diapers
    var text = "\(feeds) \(feeds == 1 ? "feed" : "feeds") and "
    text += "\(diapers) \(diapers == 1 ? "diaper" : "diapers")."
    if let snapshot, snapshot.practice != true, !snapshot.countsAreCurrent {
      let feed = snapshot.lastFeedStart.map { MinuteText.spoken($0, now: now) } ?? "not logged"
      text = "Last feed, \(feed)."
    } else if let last = marks.last(where: { $0.kind != .diaper }) {
      text += " Last feed, \(last.kind.rawValue), \(MinuteText.spoken(last.date, now: now))."
    }
    if let nursing {
      let time = nursing.formatted(.dateTime.locale(locale).hour().minute())
      text += " Nursing in progress since \(time)."
    }
    return text
  }
}
