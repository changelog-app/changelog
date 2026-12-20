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

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.showsWidgetContainerBackground) private var showsBackground
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.redactionReasons) private var redaction

  private var small: Bool { family == .systemSmall }
  private var opensApp: Bool { content.quickLogOverride != nil }
  private var timesOnly: Bool { !showsBackground || content.practice }
  private var snapshot: WidgetSnapshot? { content.snapshot }
  private var nursing: Date? { snapshot?.runningFeedStart }
  private var pumping: Date? { snapshot?.runningPumpStart }
  private var side: Side? { timesOnly ? nil : snapshot?.runningFeedSide }
  private var hidden: Bool { redaction.contains(.privacy) }

  var body: some View {
    let rows = QuickLogWidgetLayout(
      preferences: preferences, small: small, nursing: nursing != nil, pumping: pumping != nil
    ).rows
    VStack(alignment: .leading, spacing: 0) {
      if small {
        if opensApp {
          HStack(spacing: gap) {
            if content.practice { practice }
            if content.unavailable { Text("Unavailable").font(.caption) }
          }
          .padding(.bottom, Pebble.Widget.tight)
        }
      } else {
        header.invalidatableContent()
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
        if !small { Spacer(minLength: gap) }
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
    .minimumScaleFactor(0.65)
  }

  private var practice: some View {
    Text("Practice").font(.caption.weight(.semibold))
      .padding(.horizontal, 6).frame(height: 18)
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
      }
      Spacer(minLength: 0)
      if !hidden {
        Group {
          if content.unavailable {
            Text("Unavailable")
          } else if nursing != nil || pumping != nil {
            HStack(spacing: gap) {
              if let nursing { timer(nursing, glyph: CareGlyph.nursing(side), name: "Nursing") }
              if let pumping { timer(pumping, glyph: "glyph-pump", name: "Pumping") }
            }
          } else if let last {
            HStack(spacing: 4) {
              Text("Last feed").foregroundStyle(palette.textSecondary)
              Text(MinuteText.ago(last, now: now)).bold()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last feed, \(spokenAge(last))")
          } else {
            Text(empty ? "No entries yet." : "Last feed not logged")
          }
        }
        .font(.footnote.weight(.medium))
        .privacySensitive()
        .layoutPriority(1)
      }
    }
    .frame(height: Style.statusHeight)
  }

  private func timer(_ start: Date, glyph: String, name: String) -> some View {
    HStack(spacing: 4) {
      CareGlyph(name: glyph, size: 14).foregroundStyle(palette.runBar)
      Text(MinuteText.elapsed(start, now: now)).bold().foregroundStyle(palette.timer)
    }
    .widgetAccentable()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(name), \(minutes(start)) elapsed")
  }

  private var nursingButton: some View {
    button(
      nursing == nil ? "Nursing" : "Stop nursing", glyph: "glyph-nurse",
      speech: nursing == nil ? "Start nursing" : "Stop nursing",
      action: nursing == nil ? .startNursing : .stopNursing, start: nursing
    )
    .invalidatableContent()
    .privacySensitive()
  }

  @ViewBuilder private func tile(_ tile: QuickLogWidgetLayout.Tile) -> some View {
    switch tile {
    case .bottle: button("Bottle", glyph: "glyph-bottle", speech: "Log bottle", action: nil)
    case .wet: button("Wet", glyph: "glyph-wet", speech: "Log wet diaper", action: .wet)
    case .dirty: button("Dirty", glyph: "glyph-dirty", speech: "Log dirty diaper", action: .dirty)
    case .nursing: nursingButton
    case .pump:
      button(
        pumping == nil ? "Pump" : "Stop pumping", glyph: "glyph-pump",
        speech: pumping == nil ? "Start pumping" : "Stop pumping",
        action: pumping == nil ? .startPumping : .stopPumping, start: pumping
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

  private func buttonName(
    _ title: String, action: QuickLogAction?, speech: String, start: Date?
  ) -> String {
    if hidden {
      switch action {
      case .startNursing, .stopNursing: return "Nursing"
      case .startPumping, .stopPumping: return "Pump"
      default: break
      }
    }
    if opensApp { return "Open Changelog, \(title)" }
    guard let start else { return speech }
    return "\(speech), \(minutes(start))"
  }

  private func buttonLabel(_ title: String, glyph: String, start: Date?) -> some View {
    let stop = start != nil
    let image = CareGlyph(name: glyph, size: small && !stop ? Style.smallGlyph : Style.mediumGlyph)
      .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
    return Group {
      if small {
        VStack(spacing: stop ? 0 : Pebble.Widget.tight) {
          image
          if let start {
            Text("Stop")
            Text(MinuteText.elapsed(start, now: now))
          } else {
            Text(title)
          }
        }
        .font(.caption.weight(.semibold))
        .frame(idealHeight: Style.smallTile, maxHeight: .infinity)
      } else {
        HStack(spacing: gap) {
          image
          Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .frame(height: Style.mediumHeight)
      }
    }
    .padding(.horizontal, Pebble.Widget.tight)
    .frame(maxWidth: .infinity)
    .foregroundStyle(stop ? palette.stopLabel : palette.logButtonLabel)
    .background { surface(stop: stop) }
    .contentShape(Rectangle())
  }

  private func surface(stop: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: small ? Style.smallRadius : Style.mediumRadius)
    let fill = stop ? palette.stopFill : palette.logButtonFill
    let dark = scheme == .dark
    let shadow = dark ? Color.black.opacity(0.45) : Pebble.warmShadow.opacity(0.14)
    return shape.fill(mode == .accented ? Color.primary.opacity(0.16) : fill)
      .shadow(color: mode == .fullColor ? shadow : .clear, radius: dark ? 9 : 7, y: dark ? 8 : 6)
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(palette.estimateOutline, lineWidth: 1)
        }
      }
      .widgetAccentable(stop)
  }

  private func minutes(_ date: Date) -> String {
    let count = Int(max(0, now.timeIntervalSince(date)) / 60)
    return count == 1 ? "1 minute" : "\(count) minutes"
  }

  private func spokenAge(_ date: Date) -> String {
    let interval = now.timeIntervalSince(date)
    guard abs(interval) >= 60 else { return "just now" }
    let duration = Duration.seconds(Int(abs(interval) / 60) * 60)
    let age = duration.formatted(.units(allowed: [.hours, .minutes], width: .wide))
    return interval >= 0 ? "\(age) ago" : "in \(age)"
  }

  private func summary(_ marks: [WidgetSnapshot.Mark]) -> String {
    let diapers = marks.count { $0.kind == .diaper }
    let feeds = marks.count - diapers
    var text = "\(feeds) \(feeds == 1 ? "feed" : "feeds") and "
    text += "\(diapers) \(diapers == 1 ? "diaper" : "diapers")."
    if let last = marks.last(where: { $0.kind != .diaper }) {
      text += " Last feed, \(last.kind.rawValue), \(spokenAge(last.date))."
    }
    if let nursing {
      text += " Nursing in progress since \(nursing.formatted(.dateTime.hour().minute()))."
    }
    return text
  }
}

private struct QuickLogWidgetLayout {
  enum Tile: Hashable {
    case bottle, wet, dirty, nursing, pump
  }

  let preferences: LogButtonPreferences
  let small: Bool
  let nursing: Bool
  let pumping: Bool

  private var hiddenStops: [Tile] {
    var tiles: [Tile] = []
    if nursing && preferences.hidden.contains(.nursing) { tiles.append(.nursing) }
    if pumping && preferences.hidden.contains(.pump) { tiles.append(.pump) }
    return tiles
  }

  var rows: [[Tile]] {
    let order =
      small && preferences.order == LogButtonKind.allCases
      ? [.nursing, .bottle, .diaper, .pump] : preferences.order
    let visible: [Tile] = order.flatMap { kind -> [Tile] in
      let shown = !preferences.hidden.contains(kind)
      return switch kind {
      case .bottle: shown ? [.bottle] : []
      case .diaper: shown ? [.wet, .dirty] : []
      case .nursing: nursing || shown ? [.nursing] : []
      case .pump: pumping || shown ? [.pump] : []
      }
    }
    if small {
      let stops = hiddenStops
      let selected = Set((stops + visible.filter { !stops.contains($0) }).prefix(4))
      let tiles = visible.filter { selected.contains($0) }
      return [Array(tiles.prefix(2)), Array(tiles.dropFirst(2))].filter { !$0.isEmpty }
    }
    let instant = visible.filter { $0 != .nursing && $0 != .pump }
    let sessions = visible.filter { $0 == .nursing || $0 == .pump }
    return [instant, sessions].filter { !$0.isEmpty }
  }
}
