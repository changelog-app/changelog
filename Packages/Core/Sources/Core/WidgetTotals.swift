import Foundation

/// The day line, counted: the same entries in the same 12 hours, so midnight changes nothing.
extension WidgetSnapshot {
  public struct Totals: Equatable, Sendable {
    public internal(set) var feeds = 0
    /// Total bottle volume in mL.
    public internal(set) var bottleTotal = 0.0
    public internal(set) var wet = 0
    public internal(set) var dirty = 0

    /// Nil if a mark doesn't say what it adds.
    init?(_ marks: [Mark]) {
      for mark in marks {
        switch (mark.kind, mark.amount, mark.diaper) {
        case (.nursing, _, _): feeds += 1
        case (.bottle, let amount?, _):
          feeds += 1
          bottleTotal += amount
        case (.diaper, _, let kind?):
          if kind != .dirty { wet += 1 }
          if kind != .wet { dirty += 1 }
        default: return nil
        }
      }
    }
  }

  /// False after a push, until the app has the entries behind the new times.
  public var countsAreCurrent: Bool { countsFrom != nil }

  /// Nil if an entry, or what it adds, may be missing. A total is right or hidden.
  public func totals(now: Date) -> Totals? {
    let window = DayLineWindow(now: now).start...now
    guard let countsFrom, marks != nil, window.lowerBound >= countsFrom,
      var totals = Totals(visibleMarks(now: now))
    else { return nil }
    if let runningFeedStart, window.contains(runningFeedStart) { totals.feeds += 1 }
    return totals
  }

  /// Where complete marks begin. If some didn't fit, that's the oldest one kept.
  static func countsFrom(_ start: Date, _ marks: [Mark]) -> Date {
    marks.count < markLimit ? start : max(start, marks[0].date)
  }
}

extension WidgetSnapshot.Mark {
  public typealias Kind = WidgetSnapshot.RecentKind

  init?(_ entry: Entry) {
    switch entry {
    case .nursing(let start, _, let side): self.init(date: start, kind: .nursing, side: side)
    case .bottle(let date, let amount, _):
      self.init(
        date: date, kind: .bottle, side: nil, amount: amount?.value(in: .milliliters) ?? 0)
    case .diaper(let date, let kind):
      self.init(date: date, kind: .diaper, side: nil, diaper: kind)
    case .growth, .note, .pump, .pumping: return nil
    }
  }
}
