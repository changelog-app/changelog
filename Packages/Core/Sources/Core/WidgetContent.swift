import Foundation

/// What a widget shows, as one phone sends it for the others: built from the entries the server
/// has, by the code that writes this phone's own snapshot. Never a note, name, milk type, growth or
/// pump, and no running timer: those stay on the phone that started them.
public struct WidgetContent: Codable, Equatable, Sendable {
  struct Mark: Equatable, Sendable {
    let at: Int64  // swiftlint:disable:this identifier_name
    let kind: WidgetSnapshot.RecentKind
    let side: Side?
    let milliliters: Double?
    let diaper: DiaperKind?
  }

  struct Feed: Equatable, Sendable {
    let at: Int64  // swiftlint:disable:this identifier_name
    let kind: WidgetSnapshot.FeedKind
    let side: Side?
    let milliliters: Double?
  }

  struct Diaper: Equatable, Sendable {
    let at: Int64  // swiftlint:disable:this identifier_name
    let kind: DiaperKind
  }

  /// Automatic mode's result. It holds for a reader whose own fallback setting is at least this long.
  struct Estimate: Equatable, Sendable {
    let at: Int64  // swiftlint:disable:this identifier_name
    let fromMinutes: Int
  }

  let since: Int64
  /// `marks` has every feed and diaper since then, each with what it adds. Builds through 2836 don't
  /// say, and it's nil if one had to be left out.
  let complete: Bool?
  /// Builds through 2836 drop content without these five. Newer ones count the marks.
  let day: Int64
  let feeds: Int
  let bottleMilliliters: Double
  let wet: Int
  let dirty: Int
  let marks: [Mark]
  let feed: Feed?
  let diaper: Diaper?
  let estimate: Estimate?

  private enum CodingKeys: String, CodingKey {
    case since = "since_ms"
    case day = "day_ms"
    case feeds, wet, dirty, marks, feed, diaper, estimate, complete
    case bottleMilliliters = "bottle_ml"
  }

  init?(events: [CareEvent], now: Date, calendar: Calendar) {
    let summary = Self.finished(events)
    let shown = WidgetSnapshot(
      summary: summary, generatedAt: now, preference: .off, calendar: calendar)
    let start = DayLineWindow(now: now).start
    let today = summary.entries.compactMap { WidgetSnapshot.Mark($0.value) }
      .filter { calendar.isDate($0.date, inSameDayAs: now) }
    guard let totals = WidgetSnapshot.Totals(today),
      let since = Self.milliseconds(start),
      let day = Self.milliseconds(calendar.startOfDay(for: now))
    else { return nil }
    // Never earlier than the marks go back.
    self.since = Date(timeIntervalSince1970: Double(since) / 1000) < start ? since + 1 : since
    complete = shown.isComplete ? true : nil
    self.day = day
    feeds = totals.feeds
    bottleMilliliters = totals.bottleTotal
    wet = totals.wet
    dirty = totals.dirty
    marks = (shown.marks ?? []).compactMap { mark in
      Self.milliseconds(mark.date).map {
        Mark(
          at: $0, kind: mark.kind, side: mark.side, milliliters: mark.amount, diaper: mark.diaper)
      }
    }
    feed = shown.lastFeed.flatMap { feed in
      Self.milliseconds(feed.date).map {
        Feed(at: $0, kind: feed.kind, side: feed.side, milliliters: feed.amount)
      }
    }
    diaper = shown.lastDiaper.flatMap(Self.milliseconds).flatMap { date in
      shown.lastDiaperKind.map { Diaper(at: date, kind: $0) }
    }
    estimate = summary.learnedEstimate(now: now, calendar: calendar).flatMap { learned in
      Self.milliseconds(learned.date).map { Estimate(at: $0, fromMinutes: learned.fromMinutes) }
    }
  }

  /// As the app itself reads its journal, so both show the same.
  static func finished(_ events: [CareEvent]) -> Summary {
    let running = Set(
      Timeline(events: events).openSessions
        .flatMap { Timeline.observedIDs(for: $0.id, in: events) })
    return Summary(events: events.filter { !running.contains($0.id) })
  }

  private static func milliseconds(_ date: Date) -> Int64? { CareEvent.milliseconds(date) }
}

extension WidgetContent.Mark: Codable {
  private enum CodingKeys: String, CodingKey {
    case at = "at_ms"  // swiftlint:disable:this identifier_name
    case kind, side, diaper
    case milliliters = "ml"
  }
}

extension WidgetContent.Feed: Codable {
  private enum CodingKeys: String, CodingKey {
    case at = "at_ms"  // swiftlint:disable:this identifier_name
    case kind, side
    case milliliters = "ml"
  }
}

extension WidgetContent.Diaper: Codable {
  private enum CodingKeys: String, CodingKey {
    case at = "at_ms"  // swiftlint:disable:this identifier_name
    case kind
  }
}

extension WidgetContent.Estimate: Codable {
  private enum CodingKeys: String, CodingKey {
    case at = "at_ms"  // swiftlint:disable:this identifier_name
    case fromMinutes = "from_min"
  }
}
