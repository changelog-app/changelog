import Core
import SwiftUI
import WidgetKit

enum CareWidgetContent {
  case empty, emptyDemo, unavailable, practiceUnavailable
  case ready(WidgetSnapshot)
}

struct CareWidgetHeader: View {
  let content: CareWidgetContent
  let family: WidgetFamily
  let palette: PebblePalette

  var title: String? {
    let practice =
      switch content {
      case .emptyDemo, .practiceUnavailable: true
      case .ready(let snapshot): snapshot.practice == true
      case .empty, .unavailable: false
      }
    switch family {
    case .accessoryRectangular: return practice ? "Practice" : nil
    case .systemSmall: return practice ? "Practice" : "Changelog"
    default: return practice ? "Changelog · Practice" : "Changelog"
    }
  }

  var body: some View {
    switch family {
    case .accessoryRectangular:
      if let title, case .ready(let snapshot) = content {
        Text("\(title) · Updated \(snapshot.generatedAt, format: .dateTime.hour().minute())")
          .font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
      } else if let title {
        Text(title).font(.caption2)
      } else {
        updated
      }
    case .systemSmall:
      if let title { Text(title).font(.caption).fontWeight(.semibold) }
      updated
    default:
      HStack {
        if let title { Text(title) }
        Spacer()
        updated
      }
      .foregroundStyle(palette.textSecondary)
    }
  }

  @ViewBuilder private var updated: some View {
    if case .ready(let snapshot) = content {
      Text("Updated \(snapshot.generatedAt, format: .dateTime.hour().minute())").font(.caption2)
    }
  }
}

struct CareWidgetFace: View {
  let snapshot: WidgetSnapshot
  let now: Date
  let family: WidgetFamily
  let palette: PebblePalette

  private var home: Bool { family != .accessoryRectangular }
  private var compact: Bool { family == .systemSmall || !home }
  private var empty: Bool {
    snapshot.runningFeedStart == nil && snapshot.lastFeedStart == nil && snapshot.lastDiaper == nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: home ? 4 : 0) {
      CareWidgetHeader(content: .ready(snapshot), family: family, palette: palette)
      if empty {
        Text("No entries yet.")
      } else if compact {
        compactRow(
          snapshot.runningFeedStart == nil ? "Last feed" : "Feed started",
          glyph: "glyph-nurse", date: snapshot.runningFeedStart ?? snapshot.lastFeedStart)
        compactRow("Diaper", glyph: "glyph-diaper", date: snapshot.lastDiaper)
      } else {
        CareDetailsView(
          snapshot: snapshot, now: now, large: family == .systemLarge, palette: palette)
      }
    }
    .font(compact ? .caption : .subheadline)
    .foregroundStyle(home ? palette.textPrimary : Color.primary)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func compactRow(_ label: LocalizedStringKey, glyph: String, date: Date?) -> some View {
    HStack(spacing: 3) {
      if home {
        Image(decorative: glyph)
          .resizable().scaledToFit().frame(width: 16, height: 16)
          .foregroundStyle(palette.chipGlyph)
      }
      Text(label)
      Spacer(minLength: 0)
      if let date {
        if date > now {
          Text(date, format: .dateTime.hour().minute())
        } else {
          Text(MinuteText.ago(date, now: now))
        }
      } else {
        Text("Not logged")
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.6)
  }
}

struct CareDetailsView: View {
  let snapshot: WidgetSnapshot
  let now: Date
  let large: Bool
  let palette: PebblePalette

  var body: some View {
    VStack(alignment: .leading, spacing: large ? 10 : 4) {
      HStack(alignment: .top, spacing: 12) {
        feed.frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .leading, spacing: 6) {
          VStack(alignment: .leading, spacing: 0) {
            heading("Diaper")
            age(snapshot.lastDiaper)
          }
          .accessibilityElement(children: .combine)
          if let estimate = snapshot.nextFeedAround {
            VStack(alignment: .leading, spacing: 0) {
              heading("Next feed estimate")
              Text("around \(estimate, format: .dateTime.hour().minute())")
            }
            .accessibilityElement(children: .combine)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if large {
        if let today = snapshot.today(on: now) {
          Divider()
          VStack(alignment: .leading, spacing: 2) {
            heading("Today")
            ViewThatFits(in: .horizontal) {
              HStack {
                feedTotals(today)
                diaperTotals(today)
              }
              VStack(alignment: .leading) {
                feedTotals(today)
                diaperTotals(today)
              }
            }
          }
          .accessibilityElement(children: .combine)
        }
        if let recent = snapshot.recent, !recent.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 3) {
            heading("Recent entries")
            ForEach(recent.indices, id: \.self) { index in
              let row = recent[index]
              HStack {
                Image(decorative: glyph(row.kind))
                  .resizable().scaledToFit().frame(width: 16, height: 16)
                  .foregroundStyle(palette.chipGlyph)
                Text(row.kind.rawValue.capitalized)
                Spacer()
                Text(row.date, format: .dateTime.hour().minute())
              }
            }
          }
          .accessibilityElement(children: .combine)
        }
      }
    }
    .monospacedDigit()
  }

  private var feed: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let start = snapshot.runningFeedStart {
        heading("Feed started")
        Text("\(nursing(snapshot.runningFeedSide)) · \(MinuteText.elapsed(start, now: now))")
          .fontWeight(.semibold)
      } else {
        heading("Last feed")
        age(snapshot.lastFeedStart)
        if let feed = snapshot.lastFeed {
          switch feed.kind {
          case .nursing: Text(nursing(feed.side))
          case .bottle:
            Text(feed.amount.map { "Bottle · \(volume($0))" } ?? "Bottle")
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func age(_ date: Date?) -> Text {
    guard let date else { return Text("Not logged") }
    if date > now { return Text(date, format: .dateTime.hour().minute()) }
    return Text(MinuteText.ago(date, now: now)).fontWeight(.semibold)
  }

  private func nursing(_ side: Side?) -> String {
    side.map { "Nursing, \($0.rawValue)" } ?? "Nursing"
  }

  private func heading(_ title: LocalizedStringKey) -> some View {
    Text(title).font(.caption).foregroundStyle(palette.textSecondary)
  }

  private func glyph(_ kind: WidgetSnapshot.RecentKind) -> String {
    switch kind {
    case .nursing: "glyph-nurse"
    case .bottle: "glyph-bottle"
    case .diaper: "glyph-diaper"
    }
  }

  private func volume(_ milliliters: Double) -> String {
    let unit = snapshot.volumeUnit ?? .milliliters
    let amount = Volume(value: milliliters, unit: .milliliters)
    return "\(amount.formattedValue(in: unit)) \(unit.displayName)"
  }

  private func feedTotals(_ today: WidgetSnapshot.Today) -> Text {
    Text(
      "\(today.feeds) \(today.feeds == 1 ? "feed" : "feeds") · \(volume(today.bottleTotal)) by bottle"
    )
  }

  private func diaperTotals(_ today: WidgetSnapshot.Today) -> Text {
    Text("\(today.wet) wet · \(today.dirty) dirty")
  }
}
