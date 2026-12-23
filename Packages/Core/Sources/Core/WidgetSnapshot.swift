import Foundation

public struct WidgetSnapshot: Codable, Equatable, Sendable {
  public enum FeedKind: String, Codable, Sendable { case nursing, bottle }
  public enum RecentKind: String, Codable, Sendable { case nursing, bottle, diaper }

  public struct LastFeed: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: FeedKind
    public let side: Side?
    /// Bottle volume in mL, regardless of display preference.
    public let amount: Double?
  }

  public struct Recent: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: RecentKind
  }

  public struct Mark: Codable, Equatable, Sendable {
    public let date: Date
    public let kind: Kind
    public let side: Side?
  }

  public struct Today: Codable, Equatable, Sendable {
    public let day: Date
    public fileprivate(set) var feeds = 0
    /// Total bottle volume in mL.
    public fileprivate(set) var bottleTotal = 0.0
    public fileprivate(set) var wet = 0
    public fileprivate(set) var dirty = 0
  }

  public let runningFeedStart: Date?
  public let lastFeedStart: Date?
  public let lastDiaper: Date?
  public let lastDiaperKind: DiaperKind?
  public let runningPumpStart: Date?
  public let generatedAt: Date
  public let runningFeedSide: Side?
  public let lastFeed: LastFeed?
  public let nextFeedAround: Date?
  public let today: Today?
  public let recent: [Recent]?
  public let marks: [Mark]?
  public let volumeUnit: VolumeUnit?
  public let practice: Bool?
  private static let recentLimit = 5
  private static let markLimit = 48

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    let practice = try fields.decodeIfPresent(Bool.self, forKey: .practice)
    let runningFeedStart = try fields.decodeIfPresent(Date.self, forKey: .runningFeedStart)
    let lastFeedStart = try fields.decodeIfPresent(Date.self, forKey: .lastFeedStart)
    let lastDiaper = try fields.decodeIfPresent(Date.self, forKey: .lastDiaper)
    let generatedAt = try fields.decode(Date.self, forKey: .generatedAt)
    if practice == true {
      self = Self(
        practiceRunningFeedStart: runningFeedStart, lastFeedStart: lastFeedStart,
        lastDiaper: lastDiaper, generatedAt: generatedAt)
      return
    }
    self.practice = practice
    self.runningFeedStart = runningFeedStart
    self.lastFeedStart = lastFeedStart
    self.lastDiaper = lastDiaper
    self.generatedAt = generatedAt
    lastDiaperKind = try fields.decodeIfPresent(DiaperKind.self, forKey: .lastDiaperKind)
    runningPumpStart = try fields.decodeIfPresent(Date.self, forKey: .runningPumpStart)
    marks = try fields.decodeIfPresent([Mark].self, forKey: .marks).map {
      Array($0.suffix(Self.markLimit))
    }
    runningFeedSide = try fields.decodeIfPresent(Side.self, forKey: .runningFeedSide)
    lastFeed = try fields.decodeIfPresent(LastFeed.self, forKey: .lastFeed)
    nextFeedAround = try fields.decodeIfPresent(Date.self, forKey: .nextFeedAround)
    today = try fields.decodeIfPresent(Today.self, forKey: .today)
    recent = try fields.decodeIfPresent([Recent].self, forKey: .recent).map {
      Array($0.prefix(Self.recentLimit))
    }
    volumeUnit = try fields.decodeIfPresent(VolumeUnit.self, forKey: .volumeUnit)
  }

  /// Membership practice publishes times only, including when reading older unlabeled files.
  public init(practiceSummary: Summary, generatedAt: Date) {
    self.init(
      practiceRunningFeedStart: practiceSummary.openNursing?.date,
      lastFeedStart: practiceSummary.lastFeedStart, lastDiaper: practiceSummary.lastDiaper?.date,
      generatedAt: generatedAt)
  }

  public init(
    practiceRunningFeedStart: Date?, lastFeedStart: Date?, lastDiaper: Date?, generatedAt: Date,
    practice: Bool = true
  ) {
    self.runningFeedStart = practiceRunningFeedStart
    self.lastFeedStart = lastFeedStart
    self.lastDiaper = lastDiaper
    self.generatedAt = generatedAt
    self.practice = practice
    marks = nil
    runningPumpStart = nil
    lastDiaperKind = nil
    runningFeedSide = nil
    lastFeed = nil
    nextFeedAround = nil
    today = nil
    recent = nil
    volumeUnit = nil
  }

  public init(
    summary: Summary, generatedAt: Date, intervalMinutes: Int = 0,
    volumeUnit: VolumeUnit = .milliliters, practice: Bool = false
  ) {
    self.init(
      summary: summary, generatedAt: generatedAt,
      preference: intervalMinutes > 0 ? .fixed(intervalMinutes) : .off, calendar: .current,
      volumeUnit: volumeUnit, practice: practice)
  }

  public init(realTimes times: WidgetSnapshot, local: WidgetSnapshot?) {
    let local = local?.practice == true ? nil : local
    runningFeedStart = times.runningFeedStart
    lastFeedStart = times.lastFeedStart
    lastDiaper = times.lastDiaper
    generatedAt = times.generatedAt
    practice = false
    runningFeedSide = runningFeedStart == local?.runningFeedStart ? local?.runningFeedSide : nil
    lastFeed = lastFeedStart == local?.lastFeedStart ? local?.lastFeed : nil
    lastDiaperKind = lastDiaper == local?.lastDiaper ? local?.lastDiaperKind : nil
    runningPumpStart = local?.runningPumpStart
    volumeUnit = local?.volumeUnit
    // The remote times cannot update journal-wide projections.
    nextFeedAround = nil
    today = nil
    recent = nil
    marks = nil
  }

  public init(
    summary: Summary, generatedAt: Date, preference: EstimatePreference, calendar: Calendar,
    volumeUnit: VolumeUnit = .milliliters, practice: Bool = false
  ) {
    if practice {
      self = Self(practiceSummary: summary, generatedAt: generatedAt)
      return
    }
    runningFeedStart = summary.openNursing?.date
    runningPumpStart = summary.openPump?.date
    runningFeedSide = summary.openSide
    lastFeedStart = summary.lastFeedStart
    lastDiaper = summary.lastDiaper?.date
    if case .diaper(let kind) = summary.lastDiaper?.kind {
      lastDiaperKind = kind
    } else {
      lastDiaperKind = nil
    }
    self.generatedAt = generatedAt
    self.volumeUnit = volumeUnit
    self.practice = practice
    let result = summary.nextFeedEstimate(
      preference: preference, now: generatedAt, calendar: calendar)
    if case .around(let date) = result.estimate {
      nextFeedAround = date
    } else {
      nextFeedAround = nil
    }

    let details = Self.details(summary: summary, date: generatedAt, calendar: calendar)
    today = details.today
    recent = details.recent
    marks = details.marks
    lastFeed = details.lastFeed
  }

  private struct Details {
    let today: Today
    let recent: [Recent]
    let marks: [Mark]
    let lastFeed: LastFeed?
  }

  private static func details(summary: Summary, date: Date, calendar: Calendar) -> Details {
    let day = calendar.dateInterval(of: .day, for: date)
    var totals = Today(day: calendar.startOfDay(for: date))
    var rows: [Recent] = []
    let window = DayLineWindow(now: date).start...date
    var marks: [Mark] = []
    var latest: LastFeed?
    for entry in summary.entries {
      let date = entry.value.date
      let isToday = day.map { $0.start <= date && date < $0.end } ?? false
      let kind: RecentKind
      var isRunning = false
      var nursingSide: Side?
      switch entry.value {
      case .nursing(_, let end, let side):
        kind = .nursing
        isRunning = end == nil
        nursingSide = side
        if latest == nil && date == summary.lastFeedStart {
          latest = LastFeed(date: date, kind: .nursing, side: side, amount: nil)
        }
        if isToday { totals.feeds += 1 }
      case .bottle(_, let amount, _):
        kind = .bottle
        let milliliters = amount?.value(in: .milliliters)
        if latest == nil && date == summary.lastFeedStart {
          latest = LastFeed(date: date, kind: .bottle, side: nil, amount: milliliters)
        }
        if isToday {
          totals.feeds += 1
          totals.bottleTotal += milliliters ?? 0
        }
      case .diaper(_, let diaper):
        kind = .diaper
        if isToday {
          if diaper != .dirty { totals.wet += 1 }
          if diaper != .wet { totals.dirty += 1 }
        }
      case .growth, .note, .pump, .pumping: continue
      }

      // Timeline pins open sessions first. Recent rows use start times instead.
      if !isRunning, marks.count < markLimit, window.contains(date) {
        marks.append(Mark(date: date, kind: kind, side: nursingSide))
      }
      let index = rows.firstIndex { $0.date < date } ?? rows.endIndex
      if index < recentLimit {
        rows.insert(Recent(date: date, kind: kind), at: index)
        if rows.count > recentLimit { rows.removeLast() }
      }
    }
    return Details(today: totals, recent: rows, marks: marks.reversed(), lastFeed: latest)
  }

  public func visibleMarks(now: Date, quickLog: Bool = false) -> [Mark] {
    let window = DayLineWindow(now: now, quickLog: quickLog).start...now
    if let marks { return marks.filter { window.contains($0.date) } }
    return (recent ?? []).reversed().compactMap { row in
      guard window.contains(row.date),
        !(row.kind == .nursing && row.date == runningFeedStart)
      else { return nil }
      return Mark(date: row.date, kind: row.kind, side: nil)
    }
  }

  public func visibleEstimate(now: Date, quickLog: Bool = false) -> Date? {
    guard let nextFeedAround else { return nil }
    let window = DayLineWindow(now: now, quickLog: quickLog)
    return window.showsEstimate(nextFeedAround, running: runningFeedStart) ? nextFeedAround : nil
  }

  public func today(on date: Date, calendar: Calendar = .current) -> Today? {
    // A changed time zone can invalidate the saved day boundary without a midnight rollover.
    guard let today, calendar.startOfDay(for: today.day) == today.day else { return nil }
    let day = calendar.startOfDay(for: date)
    return today.day == day ? today : Today(day: day)
  }
}

extension WidgetSnapshot.Mark {
  public typealias Kind = WidgetSnapshot.RecentKind
}
