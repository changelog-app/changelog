import Core
import SwiftUI

struct FeedCard: View {
  let store: QuickLogStore
  let summary: Summary
  let now: Date
  let switchSide: (UUID, Side) -> Void
  let editRunning: (UUID) -> Void

  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .largeTitle) private var timerSize = Pebble.TypeStyle.timerBaseSize
  @ScaledMetric(relativeTo: .largeTitle) private var lastValueSize: CGFloat = 48

  var body: some View {
    VStack(spacing: 4) {
      if let open = summary.openNursing {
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
    let title = FeedText.nursingTitle(side)
    let startTime = "Started \(open.date.formatted(date: .omitted, time: .shortened))"
    let started = RowSync(open.id, in: store)?.subtitle(after: startTime) ?? "\(startTime)."
    Button {
      editRunning(open.id)
    } label: {
      runningTimer(open, title: title, side: side, started: started)
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens the entry")
    .accessibilityIdentifier("runningFeed")
    let start = Text(started)
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .accessibilityHidden(true)
    if typeSize.isAccessibilitySize {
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

  private func runningTimer(
    _ open: CareEvent, title: String, side: Side?, started: String
  ) -> some View {
    TimelineView(.periodic(from: open.date, by: 1)) { context in
      let seconds = max(
        0, Int(store.journalNow(tick: context.date).timeIntervalSince(open.date)))
      let duration = Duration.seconds(seconds).formatted(
        .units(allowed: [.hours, .minutes, .seconds], width: .wide))
      VStack(spacing: 4) {
        header(title, image: QuickLogGlyph.nursing(side).image)
        timerDigits(seconds)
          .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
          .animation(reduceMotion ? nil : .default, value: seconds)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title)
      .accessibilityValue("\(duration) elapsed. \(started)")
      .accessibilityAddTraits(.updatesFrequently)
      .contentShape(Rectangle())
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
      let split = summary.lastNursingSplit
      let splitLines = split.map(FeedText.nursingSplitLines)
      let spoken = FeedText.lastFeedLines(
        start: nursing.date, end: end, now: now, side: summary.lastNursingSide?.rawValue,
        spoken: true)
      let duration = FeedText.pastDuration(seconds: end.timeIntervalSince(nursing.date))
      let spokenDetail =
        splitLines.map { "\(spoken.ended). \($0.spoken)" }
        ?? "\(spoken.ended), \(spoken.duration), \(spoken.side)."
      completedFeed(
        image: QuickLogGlyph.nursing(summary.lastNursingSide).image,
        date: end,
        detail: (
          splitLines?.title ?? "\(FeedText.nursingTitle(summary.lastNursingSide)) · \(duration)",
          spokenDetail
        ),
        timeLabel: "Ended at", sync: RowSync(nursing.id, in: store, ended: true), split: split
      )
    } else if let bottle = summary.lastBottle, case .bottle(let amount, let milk) = bottle.kind {
      let entry = Entry.bottle(date: bottle.date, amount: amount, milk: milk)
      completedFeed(
        image: Image("glyph-bottle"), date: bottle.date,
        detail: (
          entry.logTitle(in: unit),
          "Logged \(FeedText.ago(bottle.date, now: now, spoken: true)), "
            + entry.logTitle(in: unit, spoken: true) + "."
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
    timeLabel: String, sync: RowSync?, split: NursingSplit? = nil
  ) -> some View {
    let time = date.formatted(date: .omitted, time: .shortened)
    let caption = "\(timeLabel) \(time)"
    let status = sync?.subtitle(after: caption) ?? caption
    let spokenStatus = sync?.subtitle(after: "At \(time)") ?? "At \(time)."
    return VStack(spacing: 4) {
      header("Last feed", image: image)
      Text(FeedText.ago(date, now: now))
        .font(Pebble.TypeStyle.timerValue(size: lastValueSize))
        .foregroundStyle(palette.timer)
      Text(detail.visible).font(Pebble.TypeStyle.timerElapsedLabel)
      if let split {
        NursingSplitDetail(split: split, alignment: .center)
          .font(Pebble.TypeStyle.rowSubtitle)
          .foregroundStyle(palette.textSecondary)
      }
      Text(status)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Last feed, \(detail.spoken) \(spokenStatus)")
    .accessibilityIdentifier("lastFeed")
  }

  private func header(_ title: String, image: Image) -> some View {
    HStack(spacing: Pebble.Spacing.cardHeaderGap) {
      TodayGlyph(image: image)
      Text(title).font(Pebble.TypeStyle.cardTitle)
    }
  }
}
