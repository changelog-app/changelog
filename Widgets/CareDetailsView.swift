import Core
import SwiftUI
import WidgetKit

struct CareWidgetFace: View {
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  var standby = false

  var body: some View {
    GeometryReader { proxy in face(width: proxy.size.width) }
  }

  @ViewBuilder private func face(width: CGFloat) -> some View {
    if family == .accessoryRectangular {
      CareWidgetLockScreen(content: content, now: now, width: width)
        .dynamicTypeSize(...Pebble.Widget.dynamicTypeCap)
        .carePrivacy(family)
    } else {
      CareHomeFace(
        content: content, now: now, family: family, palette: palette,
        timesOnly: standby || content.practice, width: width
      )
      .fontDesign(.rounded)
      .monospacedDigit()
      .foregroundStyle(palette.textPrimary)
      .dynamicTypeSize(...Pebble.Widget.dynamicTypeCap)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

private struct CareHomeFace: View {
  private typealias Grid = Pebble.Widget
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  let timesOnly: Bool
  let width: CGFloat

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @ScaledMetric(relativeTo: .title2) private var heroScale: CGFloat = 1
  @ScaledMetric(relativeTo: .title3) private var counterSize = Grid.counter.number

  private var snapshot: WidgetSnapshot? { content.snapshot }
  private var small: Bool { family == .systemSmall }
  private var large: Bool { family == .systemLarge }
  private var start: Date? { snapshot?.runningFeedStart }
  private var running: Bool { start != nil }
  private var feed: Date? { start ?? snapshot?.lastFeedStart }
  private var diaper: Date? { snapshot?.lastDiaper }
  private var isEmpty: Bool { feed == nil && diaper == nil }
  private var estimate: Date? { timesOnly || running ? nil : snapshot?.nextFeedAround }
  private var gap: CGFloat { large ? Grid.flexMinLarge : Grid.flexMinSmallMedium }
  var body: some View {
    if content.isDemoSession {
      practice
    } else if isEmpty {
      empty
    } else if small {
      smallFace
    } else {
      ViewThatFits(in: .vertical) {
        details(showDetails: true, showFoot: true, showCounters: large)
        if large { details(showDetails: true, showFoot: true, showCounters: false) }
        details(showDetails: false, showFoot: true, showCounters: false)
        details(showDetails: false, showFoot: false, showCounters: false)
      }
    }
  }

  private var practice: some View {
    Text(content.modeLabel).font(.caption.weight(.semibold))
      .padding(.horizontal, 6).frame(height: 18)
      .background(mode == .accented ? Color.primary.opacity(0.16) : palette.chipFill, in: Capsule())
  }

  private var empty: some View {
    VStack(alignment: .leading, spacing: 0) {
      if small && content.practice {
        practice
        Spacer(minLength: gap)
      }
      Text(content.unavailable ? "Unavailable" : "No entries yet.")
        .font(.headline).privacySensitive()
      if !content.unavailable {
        Spacer(minLength: gap)
        chart
      }
      if !small && content.practice {
        Spacer(minLength: gap)
        practice
      }
    }
  }

  private var smallFace: some View {
    VStack(alignment: .leading, spacing: 0) {
      heads(showDetails: false)
      if content.practice {
        Spacer().frame(height: Grid.tight)
        practice.accessibilityHidden(true)
      }
      Spacer(minLength: gap)
      chart
    }
  }

  private func details(showDetails: Bool, showFoot: Bool, showCounters: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      heads(showDetails: showDetails)
      Spacer(minLength: gap)
      chart
      if showCounters, !timesOnly, let totals = snapshot?.today(on: now) {
        Spacer(minLength: gap)
        counters(totals).privacySensitive()
      }
      if content.practice || (showFoot && (start != nil || estimate != nil)) {
        Spacer(minLength: gap)
        foot.privacySensitive()
      } else if let estimate {
        Color.clear.frame(height: 1).accessibilityElement()
          .accessibilityLabel(estimateSpeech(estimate)).privacySensitive()
      }
    }
  }

  private func heads(showDetails: Bool) -> some View {
    // Plan #570 step 7: Practice once, on the first element read.
    let prefix = small && content.practice ? "Practice. " : ""
    let showDetailLine = showDetails && (feedDetail != nil || diaperDetail != nil)
    return CareTimesRow {
      head(feed, glyph: feedGlyph, active: running, detail: showDetailLine ? feedDetail ?? "" : nil)
        .accessibilityElement(children: .ignore).accessibilityLabel(prefix + feedSpeech)
        .accessibilitySortPriority(2)
    } diaper: {
      head(
        diaper, glyph: "glyph-diaper", active: false,
        detail: showDetailLine ? diaperDetail ?? "" : nil
      )
      .accessibilityElement(children: .ignore).accessibilityLabel(diaperSpeech)
      .accessibilitySortPriority(1)
    }
    .privacySensitive()
  }

  private func head(_ date: Date?, glyph: String, active: Bool, detail: String?) -> some View {
    let chips = Grid.headChip
    let sizes = Grid.hero
    let slot = small ? chips.small : large ? chips.large : chips.medium
    let inset = slot + (small ? 3 : Grid.chipGap)
    let trailing: CGFloat = small ? 3 : 8
    let size = (small ? sizes.small : large ? sizes.large : sizes.medium) * heroScale
    return VStack(alignment: .leading, spacing: Grid.tight) {
      CareTimeValue(
        date: date, now: now, active: active, sizes: [size, size * CareTimeFit.smaller],
        room: width / 2 - inset - trailing,
        statusFont: small ? .caption : .headline, wrapsStatus: small,
        suffix: small ? nil : active ? (timesOnly ? "feed" : "nursing") : "ago",
        suffixColor: palette.textSecondary
      )
      .foregroundStyle(active ? palette.timer : palette.textPrimary)
      .widgetAccentable(active)
      .frame(minHeight: slot)
      .padding(.leading, inset)
      .overlay(alignment: .leading) {
        CareChip(glyph: glyph, size: slot, palette: palette, running: active)
          .widgetAccentable(glyph != "glyph-diaper")
          .accessibilityHidden(true)
      }
      if let detail {
        Text(detail.isEmpty ? " " : detail)
          .font(.footnote.weight(.medium)).foregroundStyle(palette.textSecondary)
          .lineLimit(1).minimumScaleFactor(0.7)
          .padding(.leading, inset)
      }
    }
    .padding(.trailing, trailing)
  }

  @ViewBuilder private var chart: some View {
    let marks = snapshot?.visibleMarks(now: now) ?? []
    let line = CareDayLine(
      now: now, family: family, palette: palette, marks: marks, running: start,
      side: timesOnly ? nil : snapshot?.runningFeedSide,
      estimate: timesOnly ? nil : snapshot?.visibleEstimate(now: now),
      timesOnly: timesOnly, axisOnly: isEmpty, summary: lineSpeech(marks))
    if large && !isEmpty {
      let shape = RoundedRectangle(cornerRadius: Grid.largeTray.radius)
      VStack(alignment: .leading, spacing: Grid.trayGap) {
        Text("Last 12 hours").font(.caption.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
          .accessibilityRepresentation { EmptyView() }
          .accessibilityHidden(true)
        line
      }
      .padding(Grid.largeTray.padding)
      .background(
        mode == .accented ? Color.primary.opacity(0.16) : palette.surfaceRecessed, in: shape
      )
      .overlay {
        if contrast == .increased { shape.strokeBorder(palette.separator, lineWidth: 1) }
      }
    } else {
      line
    }
  }

  private var foot: some View {
    HStack(spacing: 6) {
      if content.practice { practice }
      if let start {
        Image(systemName: "clock").widgetAccentedRenderingMode(.accentedDesaturated)
          .font(.system(size: 14)).accessibilityHidden(true)
        Text("Started \(start, format: .dateTime.hour().minute())")
      } else if let estimate {
        Circle().strokeBorder(
          palette.dayLineEstimate,
          style: StrokeStyle(lineWidth: 1.5, dash: Pebble.WidgetDayLine.estimateDash)
        ).frame(width: 14, height: 14)
        let time = Text("around \(estimate, format: .dateTime.hour().minute())")
          .fontWeight(.semibold).foregroundStyle(palette.textPrimary)
        Text("Next feed estimate: \(time)")
          .accessibilityLabel(estimateSpeech(estimate))
      }
    }
    .font(.footnote.weight(.medium)).foregroundStyle(palette.textSecondary)
    .lineLimit(1).minimumScaleFactor(0.7)
    .accessibilityElement(children: .combine)
    .accessibilityHidden(running && !content.practice)
  }
}

extension CareHomeFace {
  private func counters(_ totals: WidgetSnapshot.Today) -> some View {
    HStack(spacing: Grid.counter.columnGap) {
      counter("glyph-nurse", "\(totals.feeds)", "feeds")
      counter("glyph-bottle", volume(totals.bottleTotal), unit.displayName)
      counter("glyph-wet", "\(totals.wet)", "wet")
      counter("glyph-dirty", "\(totals.dirty)", "dirty")
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(totalsSpeech(totals))
    .accessibilitySortPriority(-1)
  }

  private func counter(_ glyph: String, _ number: String, _ caption: String) -> some View {
    HStack(spacing: Grid.counter.gap) {
      CareChip(glyph: glyph, size: Grid.counter.chip, palette: palette)
      VStack(alignment: .leading, spacing: 0) {
        Text(number).font(.system(size: counterSize, weight: .bold, design: .rounded))
        Text(caption).font(.caption2.weight(.medium)).foregroundStyle(palette.textSecondary)
      }
      .lineLimit(1).minimumScaleFactor(0.6)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension CareHomeFace {
  private var feedGlyph: String {
    if timesOnly { return "glyph-nurse" }
    if running { return CareGlyph.nursing(snapshot?.runningFeedSide) }
    if snapshot?.lastFeed?.kind == .bottle { return "glyph-bottle" }
    return CareGlyph.nursing(snapshot?.lastFeed?.side)
  }

  private var unit: VolumeUnit { snapshot?.volumeUnit ?? .milliliters }

  private func volume(_ amount: Double) -> String {
    Volume(value: amount, unit: .milliliters).formattedValue(in: unit)
  }

  private func spokenVolume(_ amount: Double) -> String {
    let number = volume(amount)
    let name = unit == .milliliters ? "milliliter" : "fluid ounce"
    return "\(number) \(name)\(number == "1" ? "" : "s")"
  }

  private func sideName(_ side: Side) -> String {
    side == .both ? "Both sides" : "\(side.rawValue.capitalized) side"
  }

  private var feedDetail: String? {
    guard !timesOnly else { return nil }
    if running { return snapshot?.runningFeedSide.map(sideName) }
    guard let latest = snapshot?.lastFeed else { return nil }
    switch latest.kind {
    case .nursing: return latest.side.map { "Nursing, \($0.rawValue)" } ?? "Nursing"
    case .bottle:
      return latest.amount.map { "Bottle, \(volume($0)) \(unit.displayName)" } ?? "Bottle"
    }
  }

  private var diaperDetail: String? {
    timesOnly ? nil : snapshot?.lastDiaperKind?.rawValue.capitalized
  }

  private func clock(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }

  private func quantity(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }

  private func elapsed(_ date: Date, active: Bool = false) -> String {
    if date > now { return clock(date) }
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes == 0 && !active { return "just now" }
    var parts: [String] = []
    if minutes >= 60 { parts.append(quantity(minutes / 60, "hour")) }
    if minutes < 60 || minutes % 60 != 0 { parts.append(quantity(minutes % 60, "minute")) }
    return parts.joined(separator: " ") + (active ? " elapsed" : " ago")
  }

  private var feedSpeech: String {
    if let start {
      let name = timesOnly ? "Feed" : "Nursing"
      let side = feedDetail.map { ", \($0.lowercased())" } ?? ""
      return "\(name)\(side), \(elapsed(start, active: true)), started \(clock(start))."
    }
    guard let feed else { return "Last feed, not logged." }
    var parts = ["Last feed"]
    if !timesOnly, let latest = snapshot?.lastFeed {
      parts.append(latest.kind.rawValue)
      if let side = latest.side { parts.append(sideName(side).lowercased()) }
      if let amount = latest.amount { parts.append(spokenVolume(amount)) }
    }
    parts.append(elapsed(feed))
    return parts.joined(separator: ", ") + "."
  }

  private var diaperSpeech: String {
    let kind = diaperDetail.map { ", \($0.lowercased())" } ?? ""
    return "Last diaper\(kind), \(diaper.map { elapsed($0) } ?? "not logged")."
  }

  private func estimateSpeech(_ date: Date) -> String {
    "Next feed estimate: around \(clock(date))."
  }

  private func totalsSpeech(_ today: WidgetSnapshot.Today) -> String {
    "Today: \(quantity(today.feeds, "feed")), \(spokenVolume(today.bottleTotal)) by bottle, "
      + "\(today.wet) wet, \(today.dirty) dirty."
  }

  private func lineSpeech(_ marks: [WidgetSnapshot.Mark]) -> String {
    guard !timesOnly, snapshot?.countsAreCurrent == true else { return "" }
    let diapers = marks.count { $0.kind == .diaper }
    var text = "\(quantity(marks.count - diapers, "feed")) and \(quantity(diapers, "diaper"))."
    if let last = marks.last(where: { $0.kind != .diaper }) {
      text += " Last feed, \(last.kind.rawValue), \(elapsed(last.date))."
    }
    if let start { text += " Nursing in progress since \(clock(start))." }
    return text
  }
}
