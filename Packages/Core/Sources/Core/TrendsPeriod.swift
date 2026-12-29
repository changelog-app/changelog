import Foundation

public struct TrendsPeriod: Equatable, Sendable {
  public enum Span: String, CaseIterable, Sendable { case week, month }

  public let span: Span
  /// The start of each day, oldest first.
  public let days: [Date]
  public let end: Date

  public var start: Date { days[0] }

  public init(_ span: Span, containing date: Date, calendar: Calendar) {
    let unit: Calendar.Component = span == .week ? .weekOfYear : .month
    let start = calendar.startOfDay(for: date)
    let interval =
      calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: start, duration: 86_400)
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

/// What Trends shows: a category, a week or month, and maybe one day of it.
public struct TrendsNavigation: Equatable, Sendable {
  public private(set) var category = TrendsCategory.feeding
  public private(set) var span = TrendsPeriod.Span.week
  public var growthField = TrendsGrowthField.weight
  /// Nil follows today into a new week or month.
  private var anchor: TrendsDate?
  private var chosen: TrendsDate?

  public init() {}

  public func period(now: Date, calendar: Calendar) -> TrendsPeriod {
    TrendsPeriod(span, containing: anchor?.start(in: calendar) ?? now, calendar: calendar)
  }

  public func selectedDay(now: Date, calendar: Calendar) -> Date? {
    guard let day = chosen?.start(in: calendar),
      period(now: now, calendar: calendar).contains(day)
    else { return nil }
    return day
  }

  public func canMoveForward(now: Date, calendar: Calendar) -> Bool {
    period(now: now, calendar: calendar).end <= now
  }

  public mutating func show(_ category: TrendsCategory) {
    guard category != self.category else { return }
    self.category = category
    chosen = nil
  }

  public mutating func show(_ span: TrendsPeriod.Span, now: Date, calendar: Calendar) {
    guard span != self.span else { return }
    let period = period(now: now, calendar: calendar)
    let target =
      selectedDay(now: now, calendar: calendar) ?? (period.contains(now) ? now : period.start)
    self.span = span
    show(target, now: now, calendar: calendar)
  }

  public mutating func move(by count: Int, now: Date, calendar: Calendar) {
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
    show(day, now: now, calendar: calendar)
    chosen = TrendsDate(day, calendar: calendar)
  }

  public mutating func step(by count: Int, now: Date, calendar: Calendar) {
    let days = period(now: now, calendar: calendar).days.filter { $0 <= now }
    guard !days.isEmpty else { return }
    let current = selectedDay(now: now, calendar: calendar).flatMap(days.firstIndex(of:))
    let index = current.map { $0 + count } ?? (count > 0 ? 0 : days.count - 1)
    select(days[min(max(index, 0), days.count - 1)], now: now, calendar: calendar)
  }
}
