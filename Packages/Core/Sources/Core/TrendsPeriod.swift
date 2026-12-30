import Foundation

public struct TrendsPeriod: Equatable, Sendable {
  public enum Span: String, CaseIterable, Sendable { case week, month, allTime }

  public let span: Span
  /// The start of each day, oldest first.
  public let days: [Date]
  public let end: Date

  public var start: Date { days[0] }

  /// All time holds only this day here. Its start depends on the log: `init(since:through:)`.
  public init(_ span: Span, containing date: Date, calendar: Calendar) {
    let unit: Calendar.Component =
      switch span {
      case .week: .weekOfYear
      case .month: .month
      case .allTime: .day
      }
    let start = calendar.startOfDay(for: date)
    let interval =
      calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: start, duration: 86_400)
    self.init(span, interval, calendar: calendar)
  }

  /// All time, from the day of `start` through today. Only today if `start` is nil or later.
  public init(since start: Date?, through now: Date, calendar: Calendar) {
    let today = TrendsPeriod(.allTime, containing: now, calendar: calendar)
    let start = min(start ?? now, now)
    self.init(.allTime, DateInterval(start: start, end: today.end), calendar: calendar)
  }

  private init(_ span: Span, _ interval: DateInterval, calendar: Calendar) {
    var days = [calendar.startOfDay(for: interval.start)]
    while let next = calendar.date(byAdding: .day, value: 1, to: days[days.count - 1]) {
      let day = calendar.startOfDay(for: next)
      guard day < interval.end, day > days[days.count - 1] else { break }
      days.append(day)
    }
    self.span = span
    self.days = days
    end = interval.end
  }

  public func contains(_ date: Date) -> Bool { start <= date && date < end }
}

/// A date on the calendar. In a new time zone, Thursday stays Thursday.
struct TrendsDate: Equatable, Sendable {
  private let parts: DateComponents

  init(_ date: Date, calendar: Calendar) {
    parts = Self.gregorian(calendar).dateComponents([.era, .year, .month, .day], from: date)
  }

  func start(in calendar: Calendar) -> Date {
    calendar.startOfDay(for: Self.gregorian(calendar).date(from: parts) ?? .distantPast)
  }

  private static func gregorian(_ calendar: Calendar) -> Calendar {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    return gregorian
  }
}

/// What Trends shows: a category, a week or month, for growth also all time, and maybe one day of it.
/// `since` is where all time starts.
public struct TrendsNavigation: Equatable, Sendable {
  public private(set) var category = TrendsCategory.feeding
  public private(set) var span = TrendsPeriod.Span.week
  /// The last week or month choice. The other categories go back to it.
  private var calendarSpan = TrendsPeriod.Span.week
  public var growthField = TrendsGrowthField.weight
  /// Nil follows today into a new week or month.
  private var anchor: TrendsDate?
  private var chosen: TrendsDate?

  public init() {}

  public func period(now: Date, calendar: Calendar, since: Date? = nil) -> TrendsPeriod {
    guard span != .allTime else {
      return TrendsPeriod(since: since, through: now, calendar: calendar)
    }
    return TrendsPeriod(span, containing: anchor?.start(in: calendar) ?? now, calendar: calendar)
  }

  public func selectedDay(now: Date, calendar: Calendar, since: Date? = nil) -> Date? {
    guard let day = chosen?.start(in: calendar),
      period(now: now, calendar: calendar, since: since).contains(day)
    else { return nil }
    return day
  }

  /// The first day to choose from, never after today. Nil: no limit.
  public func earliestDay(now: Date, calendar: Calendar, since: Date?) -> Date? {
    span == .allTime ? period(now: now, calendar: calendar, since: since).start : nil
  }

  public func canMoveForward(now: Date, calendar: Calendar) -> Bool {
    period(now: now, calendar: calendar).end <= now
  }

  public mutating func show(_ category: TrendsCategory) {
    guard category != self.category else { return }
    self.category = category
    span = calendarSpan
    chosen = nil
  }

  public mutating func show(
    _ span: TrendsPeriod.Span, now: Date, calendar: Calendar, since: Date? = nil
  ) {
    guard span != self.span, span != .allTime || category == .growth else { return }
    let selected = selectedDay(now: now, calendar: calendar, since: since)
    let period = period(now: now, calendar: calendar, since: since)
    self.span = span
    guard span != .allTime else {
      chosen = nil
      return
    }
    calendarSpan = span
    show(
      selected ?? (period.contains(now) ? now : period.start), now: now, calendar: calendar)
  }

  public mutating func move(by count: Int, now: Date, calendar: Calendar) {
    guard span != .allTime else { return }
    let start = period(now: now, calendar: calendar).start
    let unit: Calendar.Component = span == .week ? .weekOfYear : .month
    guard let target = calendar.date(byAdding: unit, value: count, to: start), target <= now
    else { return }
    show(target, now: now, calendar: calendar)
  }

  /// The week or month around this date, all days.
  public mutating func show(_ date: Date, now: Date, calendar: Calendar) {
    let current = TrendsPeriod(span, containing: date, calendar: calendar).contains(now)
    anchor = current ? nil : TrendsDate(date, calendar: calendar)
    chosen = nil
  }

  /// A day that hasn't come yet can't be chosen. Nil shows all days.
  public mutating func select(_ day: Date?, now: Date, calendar: Calendar) {
    guard let day else {
      chosen = nil
      return
    }
    guard day <= now else { return }
    if span != .allTime { show(day, now: now, calendar: calendar) }
    chosen = TrendsDate(day, calendar: calendar)
  }

  public mutating func step(by count: Int, now: Date, calendar: Calendar, since: Date? = nil) {
    let days = period(now: now, calendar: calendar, since: since).days.filter { $0 <= now }
    guard !days.isEmpty else { return }
    let current = selectedDay(now: now, calendar: calendar, since: since).flatMap(
      days.firstIndex(of:))
    let index = current.map { $0 + count } ?? (count > 0 ? 0 : days.count - 1)
    select(days[min(max(index, 0), days.count - 1)], now: now, calendar: calendar)
  }
}
