import Core
import SwiftUI

struct FeedCard: View {
  let store: QuickLogStore
  let summary: Summary
  let now: Date
  var pumping = false
  let switchSide: (UUID, Side) -> Void

  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.pebbleMode) private var mode
  @ScaledMetric(relativeTo: .largeTitle) private var timerSize = Pebble.TypeStyle.timerBaseSize
  @ScaledMetric(relativeTo: .largeTitle) private var lastValueSize: CGFloat = 48

  var body: some View {
    VStack(spacing: 4) {
      if let open = pumping ? summary.openPump : summary.openNursing {
        running(open)
      } else {
        lastFeed
      }
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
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
      VStack(spacing: 4) {
        header(title, image: pumping ? Image("glyph-pump") : nursingGlyph(side))
        let animatesDigits = !mode.isStill(reduceMotion: reduceMotion)
        timerDigits(seconds)
          .contentTransition(animatesDigits ? .numericText(countsDown: false) : .identity)
          .animation(animatesDigits ? .default : nil, value: seconds)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title)
      .accessibilityValue("\(duration) elapsed. \(started)")
      .accessibilityAddTraits(.updatesFrequently)
      .accessibilityIdentifier(pumping ? "runningPump" : "runningFeed")
    }
    let start = Text(started)
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .accessibilityHidden(true)
    if pumping || typeSize.isAccessibilitySize {
      start
    } else {
      let control = NursingSwitchButton(current: summary.openSide) { side in
        switchSide(open.id, side)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          start
          control
        }
        VStack(spacing: 4) {
          start
          control
        }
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
      let spoken = FeedText.lastFeedLines(
        start: nursing.date, end: end, now: now, side: summary.lastNursingSide?.rawValue,
        spoken: true)
      let duration = FeedText.pastDuration(seconds: end.timeIntervalSince(nursing.date))
      completedFeed(
        image: nursingGlyph(summary.lastNursingSide),
        date: end,
        detail: (
          "\(nursingTitle(summary.lastNursingSide)) · \(duration)",
          "\(spoken.ended), \(spoken.duration), \(spoken.side)"
        ),
        timeLabel: "Ended at", sync: RowSync(nursing.id, in: store, ended: true)
      )
    } else if let bottle = summary.lastBottle, case .bottle(let amount, let milk) = bottle.kind {
      let entry = Entry.bottle(date: bottle.date, amount: amount, milk: milk)
      completedFeed(
        image: Image("glyph-bottle"), date: bottle.date,
        detail: (
          entry.logTitle(in: unit),
          "Logged \(FeedText.ago(bottle.date, now: now, spoken: true)), "
            + entry.logTitle(in: unit, spoken: true)
        ),
        timeLabel: "Logged at", sync: RowSync(bottle.id, in: store)
      )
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

  private func completedFeed(
    image: Image, date: Date, detail: (visible: String, spoken: String),
    timeLabel: String, sync: RowSync?
  ) -> some View {
    let time = date.formatted(date: .omitted, time: .shortened)
    let caption = "\(timeLabel) \(time)"
    let status = sync?.subtitle(after: caption, saved: true) ?? caption
    let spokenStatus = sync?.subtitle(after: "At \(time)", saved: true) ?? "At \(time)."
    return VStack(spacing: 4) {
      header("Last feed", image: image)
      Text(FeedText.ago(date, now: now))
        .font(Pebble.TypeStyle.timerValue(size: lastValueSize))
        .foregroundStyle(palette.timer)
      Text(detail.visible).font(Pebble.TypeStyle.timerElapsedLabel)
      Text(status)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Last feed, \(detail.spoken). \(spokenStatus)")
    .accessibilityIdentifier("lastFeed")
  }

  private func header(_ title: String, image: Image) -> some View {
    HStack(spacing: Pebble.Spacing.cardHeaderGap) {
      TodayGlyph(image: image)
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
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 84
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters

  var body: some View {
    let records = rows
    if !records.isEmpty {
      VStack(spacing: 0) {
        ForEach(records, id: \.id) { record in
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
    let age = FeedText.ago(record.date, now: now)
    let spokenAge = FeedText.ago(record.date, now: now, spoken: true)
    let sync = RowSync(record.entryID, in: store)
    let spokenSubtitle = sync?.subtitle(after: spokenAge, separator: ", ") ?? spokenAge
    let time = Text(age).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
    return HStack(spacing: 12) {
      if !typeSize.isAccessibilitySize {
        time.frame(width: timeWidth, alignment: .leading)
      }
      TodayGlyph(image: Image(record.glyph))
      VStack(alignment: .leading, spacing: 4) {
        Text(record.entry.logTitle(in: unit)).font(Pebble.TypeStyle.rowTitle)
        if typeSize.isAccessibilitySize { time }
        if let sync {
          Text(sync.subtitle())
            .font(Pebble.TypeStyle.rowSubtitle)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightToday, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(record.entry.logTitle(in: unit, spoken: true)), \(spokenSubtitle)")
  }
}
