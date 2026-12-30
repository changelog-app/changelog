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
    GeometryReader { proxy in face(width: proxy.size.width) }
  }

  static func finishedNursingDetail(_ side: Side?) -> String {
    if side == .both { return String(localized: "Nursing, both sides") }
    return side.map { "Nursing, \($0.rawValue)" } ?? "Nursing"
  }

  @ViewBuilder private func face(width: CGFloat) -> some View {
    if family == .accessoryRectangular {
      CareWidgetLockScreen(content: content, now: now, width: width)
        .dynamicTypeSize(...Pebble.Widget.dynamicTypeCap)
        .carePrivacy(family)
    } else {
      CareHomeFace(
        content: content, now: now, family: family, palette: palette,
        timesOnly: standby || content.practice, width: width, margins: margins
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
  let margins: EdgeInsets

  @Environment(\.widgetRenderingMode) private var mode
  @Environment(\.redactionReasons) private var redaction
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .title2) private var heroScale: CGFloat = 1
  @ScaledMetric(relativeTo: .title2) private var smallSize = Grid.hero.small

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
    if content.isDemoSession {
      practice
    } else if isEmpty {
      ViewThatFits(in: .vertical) {
        empty(inlinePractice: false)
        if inlinesPractice { empty(inlinePractice: true) }
      }
    } else if small {
      smallFace
    } else {
      ViewThatFits(in: .vertical) {
        details(showDetails: true, showFoot: true, showCounters: large)
        if large { details(showDetails: true, showFoot: true, showCounters: false) }
        details(showDetails: false, showFoot: true, showCounters: false)
        details(
          showDetails: false, showFoot: false, showCounters: false, inlinePractice: inlinesPractice)
      }
    }
  }

  private var practice: some View {
    Text(content.modeLabel).font(.caption.weight(.semibold))
      .widgetLayoutMark(.text, "mode")
      .padding(.horizontal, 6).frame(height: 18)
      .widgetLayoutMark(.container)
      .background(mode == .accented ? Color.primary.opacity(0.16) : palette.chipFill, in: Capsule())
  }

  /// A short Medium face has no room for the capsule's own line.
  private var inlinesPractice: Bool { family == .systemMedium && content.practice }

  private func empty(inlinePractice: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if small && content.practice {
        practice
        Spacer(minLength: gap)
      }
      Text(content.unavailable ? "Unavailable" : "No entries yet.")
        .font(.headline).privacySensitive()
        .lineLimit(1).minimumScaleFactor(0.65)
        .widgetLayoutMark(.text, content.unavailable ? "unavailable" : "empty")
      if !content.unavailable {
        Spacer(minLength: gap)
        chartRow(inlinePractice)
      }
      if !small && content.practice && !inlinePractice {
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

  private func details(
    showDetails: Bool, showFoot: Bool, showCounters: Bool, inlinePractice: Bool = false
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      heads(showDetails: showDetails)
      Spacer(minLength: gap)
      chartRow(inlinePractice)
      if showCounters, !timesOnly, let totals = snapshot?.totals(now: now) {
        Spacer(minLength: gap)
        CareTotalsStrip(
          totals: totals, unit: unit, palette: palette, margins: margins,
          speech: totalsSpeech(totals), hidden: hidden
        ).privacySensitive()
      }
      if (content.practice && !inlinePractice) || (showFoot && (live || estimate != nil)) {
        Spacer(minLength: gap)
        foot.privacySensitive()
      } else if let estimate {
        Color.clear.frame(height: 1).accessibilityElement()
          .accessibilityLabel(estimateSpeech(estimate)).privacySensitive()
      }
    }
  }

  private func chartRow(_ inlinePractice: Bool) -> some View {
    HStack(spacing: gap) {
      if inlinePractice { practice.fixedSize() }
      chart
    }
  }

  private func heads(showDetails: Bool) -> some View {
    let slot = CareTimesSlot(family)
    // A status can take two lines on Small. Centre both halves on the glyphs then.
    let status = small && (isStatus(feed, active: live) || isStatus(diaper, active: false))
    // Plan #570 step 7: Practice once, on the first element read.
    let prefix = small && content.practice ? "Practice. " : ""
    return VStack(alignment: .leading, spacing: Grid.tight) {
      CareTimesRow(
        slot: slot, alignment: status ? .center : .firstTextBaseline, minHeight: slot.glyph
      ) { half in
        CareChip(
          glyph: half == .feed ? feedGlyph : "glyph-diaper", size: slot.glyph, palette: palette,
          running: half == .feed && live
        )
        .widgetAccentable(half == .feed)
      } value: { half in
        value(half == .feed ? feed : diaper, active: half == .feed && live, slot: slot)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(half == .feed ? prefix + feedSpeech : diaperSpeech)
          .accessibilitySortPriority(half == .feed ? 2 : 1)
      }
      if showDetails, feedDetail != nil || diaperDetail != nil {
        HStack(spacing: 0) {
          ForEach(Array([feedDetail, diaperDetail].enumerated()), id: \.offset) { index, detail in
            Text(detail ?? " ").lineLimit(1).widgetShrink(to: 0.5, .footnote)
              .widgetLayoutMark(.text, index == 0 ? "feed detail" : "diaper detail")
              .padding(.leading, slot.inset).padding(.trailing, slot.trailing)
              .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          }
        }
        .font(.footnote.weight(.medium)).foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      }
    }
    .accessibilityHidden(hidden)
    .privacySensitive()
  }

  private func isStatus(_ date: Date?, active: Bool) -> Bool {
    guard let date, date <= now else { return true }
    return !active && now.timeIntervalSince(date) < 60
  }

  private func value(_ date: Date?, active: Bool, slot: CareTimesSlot) -> some View {
    let sizes = Grid.hero
    let size = small ? smallSize : (large ? sizes.large : sizes.medium) * heroScale
    return CareTimeValue(
      date: date, now: now, active: active,
      sizes: CareTimeFit.sizes(
        family, scaled: size, keepsMinutes: CareTimeFit.keepsMinutes(date, now: now)),
      room: slot.room(width),
      statusFont: small ? .caption : .headline, wrapsStatus: small,
      suffix: small ? nil : active ? (timesOnly ? "feed" : "nursing") : "ago",
      suffixColor: palette.textSecondary
    )
    .foregroundStyle(active ? palette.timer : palette.textPrimary)
    .widgetAccentable(active)
  }

  @ViewBuilder private var chart: some View {
    let marks = snapshot?.visibleMarks(now: now) ?? []
    let line = CareDayLine(
      now: now, family: family, palette: palette, marks: marks, running: start,
      side: timesOnly ? nil : snapshot?.runningFeedSide,
      estimate: timesOnly ? nil : snapshot?.estimateMarker(now: now),
      timesOnly: timesOnly, axisOnly: isEmpty, summary: lineSpeech(marks)
    )
    .widgetLayoutMark(.region, "day line")
    if large && !isEmpty {
      VStack(alignment: .leading, spacing: Grid.titleGap) {
        Text("Last 12 hours").font(.caption.weight(.semibold))
          .widgetLayoutMark(.text, "day-line title")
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
          .widgetLayoutMark(.obstacle, "start glyph")
        Text("Started \(start, format: clockFormat)")
          .widgetLayoutMark(.text, "start time")
      } else if let estimate {
        Circle().strokeBorder(
          palette.estimateDash(for: contrast),
          style: StrokeStyle(lineWidth: 1.5, dash: Pebble.WidgetDayLine.estimateDash)
        ).frame(width: 14, height: 14).widgetLayoutMark(.obstacle, "estimate glyph")
        let time = Text(CareEstimateText.around(estimate, now: now, format: clockFormat))
          .fontWeight(.semibold).foregroundStyle(palette.textPrimary)
        Text("Next feed estimate: \(time)")
          .widgetLayoutMark(.text, "estimate time")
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
    case .nursing:
      return CareWidgetFace.finishedNursingDetail(latest.side)
    case .bottle:
      return latest.amount.map { "Bottle, \(volume($0)) \(unit.displayName)" } ?? "Bottle"
    }
  }

  private var diaperDetail: String? {
    timesOnly ? nil : snapshot?.lastDiaperKind?.rawValue.capitalized
  }

  private var clockFormat: Date.FormatStyle { .dateTime.locale(locale).hour().minute() }

  private func clock(_ date: Date) -> String { date.formatted(clockFormat) }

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

  /// Empty while iOS hides details: a hidden element's label stays readable in the accessibility tree.
  private var feedSpeech: String {
    if hidden { return "" }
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
    if hidden { return "" }
    let kind = diaperDetail.map { ", \($0.lowercased())" } ?? ""
    return "Last diaper\(kind), \(diaper.map { elapsed($0) } ?? "not logged")."
  }

  private func estimateSpeech(_ date: Date) -> String {
    "Next feed estimate: \(CareEstimateText.around(date, now: now, format: clockFormat))."
  }

  private func totalsSpeech(_ totals: WidgetSnapshot.Totals) -> String {
    "Last 12 hours: \(quantity(totals.feeds, "feed")), \(spokenVolume(totals.bottleTotal)) by bottle, "
      + "\(totals.wet) wet, \(totals.dirty) dirty."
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
