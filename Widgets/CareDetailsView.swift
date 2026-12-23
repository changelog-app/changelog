import Core
import SwiftUI
import WidgetKit

struct CareWidgetFace: View {
  let content: CareWidgetContent
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette
  var standby = false
  var margins = EdgeInsets()

  var body: some View {
    if family == .accessoryRectangular {
      CareWidgetLockScreen(content: content, now: now)
        .dynamicTypeSize(...Pebble.Widget.dynamicTypeCap)
        .carePrivacy(family)
    } else {
      CareHomeFace(
        content: content, now: now, family: family, palette: palette,
        timesOnly: standby || content.practice, margins: margins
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
  let margins: EdgeInsets

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.redactionReasons) private var redaction
  @ScaledMetric(relativeTo: .title2) private var heroScale: CGFloat = 1
  @ScaledMetric(relativeTo: .title3) private var counterSize = Grid.counter.number

  private var snapshot: WidgetSnapshot? { content.snapshot }
  private var small: Bool { family == .systemSmall }
  private var large: Bool { family == .systemLarge }
  private var start: Date? { snapshot?.runningFeedStart }
  private var running: Bool { start != nil }
  // #626: under privacy redaction a running feed draws like an idle one (chip, hero, foot).
  private var hidden: Bool { CareWidgetPrivacy.redacts(family) && redaction.contains(.privacy) }
  private var live: Bool { running && !hidden }
  private var feed: Date? { start ?? snapshot?.lastFeedStart }
  private var diaper: Date? { snapshot?.lastDiaper }
  private var isEmpty: Bool { feed == nil && diaper == nil }
  private var estimate: Date? { timesOnly || running || hidden ? nil : snapshot?.nextFeedAround }
  private var gap: CGFloat { large ? Grid.flexMinLarge : Grid.flexMinSmallMedium }
  var body: some View {
    if isEmpty {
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
    Text("Practice").font(.caption.weight(.semibold))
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

  private var feedChip: some View {
    let sizes = Grid.headChip
    return CareChip(
      glyph: feedGlyph, size: small ? sizes.small : large ? sizes.large : sizes.medium,
      palette: palette, running: live
    ).widgetAccentable()
  }

  private var smallFace: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        feedChip.accessibilityHidden(true)
        Spacer(minLength: 4)
        if content.practice {
          practice.accessibilityLabel("Practice. \(diaperSpeech)")
        } else {
          HStack(spacing: 4) {
            CareGlyph(name: "glyph-diaper", size: 13)
            Text(diaper.map { age($0).replacingOccurrences(of: " ago", with: "") } ?? "Not logged")
              .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
          }
          .foregroundStyle(palette.textSecondary)
          .accessibilityElement(children: .ignore).accessibilityLabel(diaperSpeech)
        }
      }.privacySensitive()
      Spacer(minLength: gap)
      hero(feed, active: live)
        .accessibilityElement(children: .ignore).accessibilityLabel(feedSpeech)
        .accessibilitySortPriority(2).privacySensitive()
      Spacer(minLength: gap)
      chart
    }
  }

  private func details(showDetails: Bool, showFoot: Bool, showCounters: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 0) {
        HStack(spacing: Grid.chipGap) {
          feedChip
          head(feed, active: live, detail: showDetails ? feedDetail : nil)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(feedSpeech)
        Spacer(minLength: Grid.groupGap)
        HStack(spacing: Grid.chipGap) {
          CareChip(
            glyph: "glyph-diaper", size: large ? Grid.headChip.large : Grid.headChip.medium,
            palette: palette)
          head(diaper, active: false, detail: showDetails ? diaperDetail : nil)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(diaperSpeech)
      }.privacySensitive()
      Spacer(minLength: gap)
      chart
      if showCounters, !timesOnly, let totals = snapshot?.today(on: now) {
        Spacer(minLength: gap)
        counters(totals).privacySensitive()
      }
      if content.practice || (showFoot && (live || estimate != nil)) {
        Spacer(minLength: gap)
        foot.privacySensitive()
      } else if let estimate {
        Color.clear.frame(height: 1).accessibilityElement()
          .accessibilityLabel(estimateSpeech(estimate)).privacySensitive()
      }
    }
  }

  private func head(_ date: Date?, active: Bool, detail: String?) -> some View {
    VStack(alignment: .leading, spacing: Grid.tight) {
      hero(date, active: active)
      if let detail {
        Text(detail).font(.footnote.weight(.medium)).foregroundStyle(palette.textSecondary)
          .lineLimit(1).minimumScaleFactor(0.7)
      }
    }
  }

  private func hero(_ date: Date?, active: Bool) -> some View {
    let sizes = Grid.hero
    let size = (small ? sizes.small : large ? sizes.large : sizes.medium) * heroScale
    return Group {
      if let date, date <= now, active || now.timeIntervalSince(date) >= 60 {
        let text = DayLineWindow.hero(since: date, now: now, running: active)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          let spacing = size * sizes.unitScale * sizes.unitSpaceEm
          HStack(alignment: .firstTextBaseline, spacing: spacing) {
            ForEach(text.split(separator: " "), id: \.self) { part in
              HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(String(part.dropLast())).font(
                  .system(size: size, weight: .bold, design: .rounded))
                Text(String(part.suffix(1)))
                  .font(.system(size: size * sizes.unitScale, weight: .bold, design: .rounded))
              }
            }
          }
          .foregroundStyle(active ? palette.timer : palette.textPrimary).widgetAccentable(active)
          Text(active ? (timesOnly ? "feed" : "nursing") : "ago")
            .font(.footnote.weight(.medium)).foregroundStyle(palette.textSecondary)
        }
        .frame(height: size * 1.08)
      } else {
        Text(date.map(age) ?? "Not logged").font(.headline)
      }
    }
    .lineLimit(1).minimumScaleFactor(0.65)
  }

  @ViewBuilder private var chart: some View {
    let marks = snapshot?.visibleMarks(now: now) ?? []
    let line = CareDayLine(
      now: now, family: family, palette: palette, marks: marks, running: start,
      side: timesOnly ? nil : snapshot?.runningFeedSide,
      estimate: timesOnly ? nil : snapshot?.visibleEstimate(now: now),
      timesOnly: timesOnly, axisOnly: isEmpty, summary: lineSpeech(marks))
    if large && !isEmpty {
      VStack(alignment: .leading, spacing: Grid.titleGap) {
        Text("Last 12 hours").font(.caption.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
          .accessibilityRepresentation { EmptyView() }
          .accessibilityHidden(true)
        line
      }
    } else {
      line
    }
  }

  private var foot: some View {
    HStack(spacing: 6) {
      if content.practice { practice }
      if let start, !hidden {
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
    .padding(.vertical, Grid.counter.stripPadding)
    .background {
      Rectangle()
        .fill(mode == .accented ? Color.primary.opacity(0.16) : palette.surfaceRecessed)
        .border(contrast == .increased ? palette.estimateOutline(for: contrast) : .clear)
        .padding(.leading, -margins.leading)
        .padding(.trailing, -margins.trailing)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(totalsSpeech(totals))
    .accessibilitySortPriority(-1)
    .accessibilityHidden(hidden)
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
    if timesOnly || hidden { return "glyph-nurse" }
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
    guard !timesOnly, !hidden else { return nil }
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
  private func age(_ date: Date) -> String {
    date > now ? clock(date) : MinuteText.ago(date, now: now)
  }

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
    guard !timesOnly else { return "" }
    let diapers = marks.count { $0.kind == .diaper }
    var text = "\(quantity(marks.count - diapers, "feed")) and \(quantity(diapers, "diaper"))."
    if let last = marks.last(where: { $0.kind != .diaper }) {
      text += " Last feed, \(last.kind.rawValue), \(elapsed(last.date))."
    }
    if let start { text += " Nursing in progress since \(clock(start))." }
    return text
  }
}
