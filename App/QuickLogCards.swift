import Core
import SwiftUI

/// Stands in for the bands and the six-hour line until something is logged.
struct EmptyLogPrompt: View {
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(spacing: 0) {
      if typeSize.isAccessibilitySize {
        Color.clear.frame(height: Pebble.Spacing.readingInset)
      } else {
        Spacer(minLength: Pebble.Spacing.readingInset).frame(maxHeight: 100)
      }
      VStack(spacing: 4) {
        Text("Nothing here yet.").font(.title2.weight(.semibold))
        Text("Your first entry starts the day.").foregroundStyle(palette.textSecondary)
      }
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Nothing here yet. Your first entry starts the day.")
      .accessibilityAddTraits(.isStaticText)
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
  }
}

struct FeedCard: View {
  let store: QuickLogStore
  let summary: Summary
  let now: Date
  let editRunning: (UUID) -> Void

  @Environment(\.pebblePalette) private var palette
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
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
      RunningFeedTimer(
        start: open.date, title: title, started: started, now: { store.journalNow(tick: $0) },
        header: { header(title, image: QuickLogGlyph.nursing(side).image) })
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens the entry")
    .accessibilityIdentifier("runningFeed")
    Text(started)
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .accessibilityHidden(true)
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
      Text("No feeds yet.")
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
