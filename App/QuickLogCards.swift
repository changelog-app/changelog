import Core
import SwiftUI

struct EstimateBox: View {
  let estimate: NextFeedEstimate
  let intervalMinutes: Int

  @Environment(\.pebblePalette) private var palette

  var body: some View {
    switch estimate {
    case .off:
      card(
        Text("Next feed estimate is off"),
        detail: Text("Turn it on in Settings › Changelog › Feed interval.")
      )
    case .noFeed:
      card(Text("Next feed estimate: after the first feed"))
    case .running:
      EmptyView()
    case .around(let date):
      let time = Text(date.formatted(date: .omitted, time: .shortened)).bold()
      card(
        Text("Next feed estimate: around \(time)"),
        detail: formattedInterval.map { Text("Every \($0), from your setting") }
      )
    }
  }

  private var formattedInterval: String? {
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = [.hour, .minute]
    formatter.unitsStyle = .abbreviated
    return formatter.string(
      from: DateComponents(hour: intervalMinutes / 60, minute: intervalMinutes % 60))
  }

  private func card(_ title: Text, detail: Text? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Pebble.Spacing.estimateIconGap) {
      Image(systemName: "clock")
        .font(Pebble.TypeStyle.estimate)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        title.font(Pebble.TypeStyle.estimate)
        if let detail {
          detail
            .font(Pebble.TypeStyle.estimateFootnote)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.estimatePaddingHorizontal)
    .padding(.vertical, Pebble.Spacing.estimatePaddingVertical)
    .overlay {
      RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox)
        .strokeBorder(
          palette.estimateOutline,
          style: StrokeStyle(
            lineWidth: Pebble.Stroke.estimateStroke, dash: Pebble.Stroke.estimateDash)
        )
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("nextFeedEstimate")
  }
}

struct FeedCard: View {
  let summary: Summary
  let switchSide: (UUID, Side) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .largeTitle) private var timerSize = Pebble.TypeStyle.timerBaseSize
  @ScaledMetric(relativeTo: .title) private var lastValueSize: CGFloat = 40

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) {
      if let open = summary.openNursing {
        running(open)
      } else {
        lastFeed
      }
    }
    .frame(
      maxWidth: .infinity,
      minHeight: Pebble.Size.chipToday + Pebble.Spacing.timerTopGap
        + min(timerSize, Pebble.TypeStyle.timerMaxSize)
        + Pebble.Spacing.cardFooterTopGap + Pebble.Size.pillHeight,
      alignment: .topLeading
    )
    .padding(.horizontal, Pebble.Spacing.cardPaddingHorizontal)
    .padding(.top, Pebble.Spacing.cardPaddingTop)
    .padding(.bottom, Pebble.Spacing.cardPaddingBottom)
    .pebbleRecessed(radius: Pebble.Radius.card)
  }

  @ViewBuilder private func running(_ open: CareEvent) -> some View {
    let side = summary.openSide
    let title = nursingTitle(side)
    let started = "Started \(open.date.formatted(date: .omitted, time: .shortened))."
    TimelineView(.periodic(from: open.date, by: 1)) { context in
      let seconds = max(0, Int(context.date.timeIntervalSince(open.date)))
      let duration = Duration.seconds(seconds).formatted(
        .units(allowed: [.hours, .minutes, .seconds], width: .wide))
      VStack(alignment: .leading, spacing: Pebble.Spacing.timerTopGap) {
        header(title, image: nursingGlyph(side))
        let digits = timerDigits(seconds)
          .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
          .animation(reduceMotion ? nil : .default, value: seconds)
        let elapsed = Text("elapsed")
          .font(Pebble.TypeStyle.timerElapsedLabel)
          .foregroundStyle(palette.textSecondary)
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            digits
            elapsed
          }
          VStack(alignment: .leading, spacing: 0) {
            digits
            elapsed
          }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title)
      .accessibilityValue("\(duration) elapsed. \(started)")
      .accessibilityAddTraits(.updatesFrequently)
      .accessibilityIdentifier("runningFeed")
    }
    runningFooter(open, started: started)
  }

  private func runningFooter(_ open: CareEvent, started: String) -> some View {
    let vertical = typeSize.isAccessibilitySize
    let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout {
      Text(started)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
      let destination: Side = summary.openSide == .left ? .right : .left
      Button {
        switchSide(open.id, destination)
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "arrow.left.arrow.right")
            .font(.system(size: Pebble.Size.pillGlyph))
            .accessibilityHidden(true)
          Text("Switch to \(destination.rawValue)").font(Pebble.TypeStyle.pillLabel)
        }
        .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
        .frame(maxWidth: vertical ? .infinity : nil, minHeight: Pebble.Size.pillHeight)
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("switchSide")
    }
  }

  private func timerDigits(_ seconds: Int) -> some View {
    let hours = seconds >= 3600
    let first = hours ? seconds / 3600 : seconds / 60
    let second = hours ? (seconds / 60) % 60 : seconds % 60
    let firstUnit = Text(hours ? "h" : "m").font(Pebble.TypeStyle.timerUnit(size: timerSize))
    let secondUnit = Text(hours ? "m" : "s").font(Pebble.TypeStyle.timerUnit(size: timerSize))
    let trailing = second.formatted(.number.precision(.integerLength(hours ? 2...2 : 1...2)))
    return Text("\(first)\(firstUnit) \(trailing)\(secondUnit)")
      .font(Pebble.TypeStyle.timerValue(size: timerSize))
      .monospacedDigit()
      .foregroundStyle(palette.timer)
  }

  @ViewBuilder private var lastFeed: some View {
    let end = summary.lastNursingEnd
    let bottleDate = summary.lastBottle?.date ?? .distantPast
    if let nursing = summary.lastNursing, let end, end >= bottleDate {
      header("Last feed", image: nursingGlyph(summary.lastNursingSide))
      let minutes = max(0, Int(end.timeIntervalSince(nursing.date)) / 60)
      let hours = minutes / 60
      let remainder = minutes % 60
      let value =
        hours > 0
        ? Text(
          "\(quantity(hours.formatted(), unit: "h")) \(quantity(remainder.formatted(), unit: "min"))"
        )
        : quantity(minutes.formatted(), unit: "min")
      lastValue(value, detail: nursingTitle(summary.lastNursingSide).lowercased())
      status("Ended", date: end)
    } else if let bottle = summary.lastBottle, case .bottle(let amount) = bottle.kind {
      header("Last feed", image: Image("glyph-bottle"))
      if let amount {
        lastValue(
          quantity(amount.value.formatted(), unit: amount.unit.displayName), detail: "bottle")
      } else {
        Text("Bottle").font(Pebble.TypeStyle.cardTitle)
      }
      status("Logged", date: bottle.date)
    } else {
      header("Last feed", image: Image("glyph-nurse"))
      Text(
        summary.lastDiaper == nil
          ? "Nothing here yet. Your first entry starts the day." : "No feeds yet."
      )
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
    }
  }

  private func status(_ prefix: String, date: Date) -> some View {
    Text("\(prefix) \(date.formatted(date: .omitted, time: .shortened)). Saved on this iPhone.")
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
  }

  private func quantity(_ number: String, unit: String) -> Text {
    let unitText = Text(unit).font(
      .system(size: lastValueSize * 0.5, weight: .bold, design: .rounded))
    return Text("\(number) \(unitText)")
  }

  private func lastValue(_ quantity: Text, detail: String) -> some View {
    let value =
      quantity
      .font(.system(size: lastValueSize, weight: .bold, design: .rounded)).monospacedDigit()
    let label = Text(detail).font(Pebble.TypeStyle.timerElapsedLabel).foregroundStyle(
      palette.textSecondary)
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        value
        label
      }
      VStack(alignment: .leading, spacing: 0) {
        value
        label
      }
    }
  }

  private func header(_ title: String, image: Image) -> some View {
    HStack(spacing: Pebble.Spacing.cardHeaderGap) {
      GlyphChip(image: image)
      Text(title).font(Pebble.TypeStyle.cardTitle)
    }
  }

  private func nursingTitle(_ side: Side?) -> String {
    switch side {
    case .left: "Nursing, left side"
    case .right: "Nursing, right side"
    case .both: "Nursing, both sides"
    case nil: "Nursing"
    }
  }

  private func nursingGlyph(_ side: Side?) -> Image {
    switch side {
    case .left: Image("glyph-nurse")
    case .right: Image("glyph-nurseR")
    case .both: Image(systemName: "circle.fill")
    case nil: Image(systemName: "circle")
    }
  }
}

struct RecordTray: View {
  let summary: Summary
  let now: Date
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(spacing: 0) {
      row(bottleTitle, image: Image("glyph-bottle"), date: summary.lastBottle?.date)
        .accessibilityIdentifier("lastBottle")
      Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
        .padding(.leading, Pebble.Spacing.separatorLeadingInset)
        .accessibilityHidden(true)
      row(diaperTitle, image: Image("glyph-diaper"), date: summary.lastDiaper?.date)
        .accessibilityIdentifier("lastDiaper")
    }
    .padding(.vertical, Pebble.Spacing.trayPaddingVertical)
    .pebbleRecessed(radius: Pebble.Radius.tray)
  }

  private var bottleTitle: String {
    guard case .bottle(let volume?) = summary.lastBottle?.kind else { return "Bottle" }
    return "Bottle, \(volume.value.formatted()) \(volume.unit.displayName)"
  }

  private var diaperTitle: String {
    guard case .diaper(let kind) = summary.lastDiaper?.kind else { return "Diaper" }
    return "Diaper, \(kind.rawValue)"
  }

  private func row(_ title: String, image: Image, date: Date?) -> some View {
    HStack(spacing: Pebble.Spacing.rowChipToText) {
      GlyphChip(image: image)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Pebble.TypeStyle.rowTitle)
        Text(date.map(relativeTime) ?? "None yet")
          .font(Pebble.TypeStyle.rowSubtitle)
          .foregroundStyle(palette.textSecondary)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightToday, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.rowPaddingHorizontal)
    .accessibilityElement(children: .combine)
  }

  private func relativeTime(_ date: Date) -> String {
    let interval = now.timeIntervalSince(date)
    let minutes = Int(abs(interval)) / 60
    guard minutes > 0 else { return "just now" }
    if minutes >= 24 * 60 {
      let formatter = RelativeDateTimeFormatter()
      return formatter.localizedString(for: date, relativeTo: now)
    }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [hours > 0 ? "\(hours) h" : nil, remainder > 0 ? "\(remainder) min" : nil]
    let value = parts.compactMap { $0 }.joined(separator: " ")
    return interval >= 0 ? "\(value) ago" : "in \(value)"
  }
}

private struct GlyphChip: View {
  let image: Image
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    image.resizable().scaledToFit()
      .frame(width: Pebble.Size.chipGlyphToday, height: Pebble.Size.chipGlyphToday)
      .foregroundStyle(palette.chipGlyph)
      .frame(width: Pebble.Size.chipToday, height: Pebble.Size.chipToday)
      .background(palette.chipFill, in: Circle())
      .accessibilityHidden(true)
  }
}
