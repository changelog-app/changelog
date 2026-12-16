import Core
import SwiftUI

struct EstimateBox: View {
  let estimate: NextFeedEstimate
  let intervalMinutes: Int

  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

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
      card(Text("Next feed estimate: around \(time)"), detail: intervalFootnote)
    }
  }

  private var intervalFootnote: Text {
    let hours = intervalMinutes / 60
    let minutes = intervalMinutes % 60
    if hours == 0 { return Text("Every \(minutes) min, from your setting") }
    if minutes == 0 { return Text("Every \(hours) h, from your setting") }
    return Text("Every \(hours) h \(minutes) min, from your setting")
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
          palette.estimateOutline(for: contrast),
          style: StrokeStyle(
            lineWidth: Pebble.Size.estimateStroke, dash: Pebble.Size.estimateDash)
        )
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("nextFeedEstimate")
  }
}

struct FeedCard: View {
  let store: QuickLogStore
  let summary: Summary
  var pumping = false
  let switchSide: (UUID, Side) -> Void

  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.pebbleMode) private var mode
  @ScaledMetric(relativeTo: .largeTitle) private var timerSize = Pebble.TypeStyle.timerBaseSize
  @ScaledMetric(relativeTo: .title) private var lastValueSize: CGFloat = 40

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) {
      if let open = pumping ? summary.openPump : summary.openNursing {
        running(open)
      } else if store.syncEnabled {
        VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) { lastFeed }
          .accessibilityElement(children: .combine)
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
    let title = pumping ? "Pumping" : nursingTitle(side)
    let startTime = "Started \(open.date.formatted(date: .omitted, time: .shortened))"
    let started = RowSync(open.id, in: store)?.subtitle(after: startTime) ?? "\(startTime)."
    TimelineView(.periodic(from: open.date, by: 1)) { context in
      let seconds = max(0, Int(context.date.timeIntervalSince(open.date)))
      let duration = Duration.seconds(seconds).formatted(
        .units(allowed: [.hours, .minutes, .seconds], width: .wide))
      VStack(alignment: .leading, spacing: Pebble.Spacing.timerTopGap) {
        header(title, image: pumping ? Image("glyph-pump") : nursingGlyph(side))
        let animatesDigits = !mode.isStill(reduceMotion: reduceMotion)
        let digits = timerDigits(seconds)
          .contentTransition(animatesDigits ? .numericText(countsDown: false) : .identity)
          .animation(animatesDigits ? .default : nil, value: seconds)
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
      .accessibilityIdentifier(pumping ? "runningPump" : "runningFeed")
    }
    if pumping || typeSize.isAccessibilitySize {
      Text(started)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
        .accessibilityHidden(true)
    } else {
      runningFooter(open, started: started)
    }
  }

  private func runningFooter(_ open: CareEvent, started: String) -> some View {
    HStack {
      Text(started)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
      let destination: Side = summary.openSide == .left ? .right : .left
      NursingSwitchButton(destination: destination) {
        switchSide(open.id, destination)
      }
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
      status("Ended", date: end, sync: RowSync(nursing.id, in: store, ended: true))
    } else if let bottle = summary.lastBottle, case .bottle(let amount, let milk) = bottle.kind {
      let entry = Entry.bottle(date: bottle.date, amount: amount, milk: milk)
      header("Last feed", image: Image("glyph-bottle"))
      if let amount {
        lastValue(
          quantity(amount.formattedValue(in: unit), unit: unit.displayName),
          detail: milk.map { "\($0.displayName.lowercased()) bottle" } ?? "bottle"
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.logTitle(in: unit, spoken: true))
      } else {
        Text(entry.logTitle(in: unit))
          .font(Pebble.TypeStyle.cardTitle)
      }
      status("Logged", date: bottle.date, sync: RowSync(bottle.id, in: store))
    } else {
      header("Last feed", image: Image("glyph-nurse"))
      Text(
        store.entries.isEmpty
          ? "Nothing here yet. Your first entry starts the day." : "No feeds yet."
      )
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
    }
  }

  private func status(_ prefix: String, date: Date, sync: RowSync?) -> some View {
    let time = "\(prefix) \(date.formatted(date: .omitted, time: .shortened))"
    let text = sync?.subtitle(after: time, saved: true) ?? "\(time). Saved on this iPhone."
    return Text(text)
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
  let store: QuickLogStore
  let summary: Summary
  let now: Date
  let addAmount: (TimelineEntry) -> Void
  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters

  var body: some View {
    let records = rows
    if !records.isEmpty {
      VStack(spacing: 0) {
        ForEach(records, id: \.id) { record in
          if record.id != records.first?.id {
            Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
              .padding(.leading, Pebble.Spacing.separatorLeadingInset)
              .accessibilityHidden(true)
          }
          if case .pump(_, nil, _) = record.entry, let pump = summary.lastPump {
            Button {
              addAmount(pump)
            } label: {
              row(record)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Add the pump amount")
            .accessibilityIdentifier(record.id)
          } else {
            row(record).accessibilityIdentifier(record.id)
          }
        }
      }
      .padding(.vertical, Pebble.Spacing.trayPaddingVertical)
      .pebbleRecessed(radius: Pebble.Radius.tray)
    }
  }

  private struct Record {
    let id: String
    let entryID: UUID
    let entry: Entry
    let glyph: String
    let date: Date
  }

  private var rows: [Record] {
    let idle = summary.openNursing == nil && summary.openPump == nil
    let nursingWasLast =
      (summary.lastNursingEnd ?? .distantPast) >= (summary.lastBottle?.date ?? .distantPast)
    return [
      summary.openNursing == nil && !(idle && nursingWasLast) ? nursingRecord : nil,
      idle && !nursingWasLast ? nil : bottleRecord,
      summary.openPump == nil ? pumpRecord : nil,
      diaperRecord,
    ].compactMap { $0 }
  }

  private var nursingRecord: Record? {
    guard let feed = summary.lastNursing, let end = summary.lastNursingEnd else { return nil }
    let entry = Entry.nursing(start: feed.date, end: end, side: summary.lastNursingSide)
    return Record(
      id: "lastNursing", entryID: feed.id, entry: entry,
      glyph: summary.lastNursingSide == .right ? "glyph-nurseR" : "glyph-nurse", date: end)
  }

  private var bottleRecord: Record? {
    guard let bottle = summary.lastBottle, case .bottle(let amount, let milk) = bottle.kind
    else { return nil }
    let entry = Entry.bottle(date: bottle.date, amount: amount, milk: milk)
    return Record(
      id: "lastBottle", entryID: bottle.id, entry: entry, glyph: "glyph-bottle", date: bottle.date)
  }

  private var pumpRecord: Record? {
    guard let pump = summary.lastPump, case .pump(let end, _, _) = pump.value else { return nil }
    return Record(
      id: "lastPump", entryID: pump.id, entry: pump.value, glyph: "glyph-pump", date: end)
  }

  private var diaperRecord: Record? {
    guard let diaper = summary.lastDiaper, case .diaper(let kind) = diaper.kind else { return nil }
    return Record(
      id: "lastDiaper", entryID: diaper.id, entry: .diaper(date: diaper.date, kind: kind),
      glyph: "glyph-diaper", date: diaper.date)
  }

  private func row(_ record: Record) -> some View {
    let age = relativeTime(record.date)
    let subtitle = RowSync(record.entryID, in: store)?.subtitle(after: age, separator: ", ") ?? age
    return HStack(spacing: Pebble.Spacing.rowChipToText) {
      GlyphChip(image: Image(record.glyph))
      VStack(alignment: .leading, spacing: 2) {
        Text(record.entry.logTitle(in: unit)).font(Pebble.TypeStyle.rowTitle)
        Text(subtitle)
          .font(Pebble.TypeStyle.rowSubtitle)
          .foregroundStyle(palette.textSecondary)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightToday, alignment: .leading)
    .padding(.horizontal, Pebble.Spacing.rowPaddingHorizontal)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(record.entry.logTitle(in: unit, spoken: true)), \(subtitle)")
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
