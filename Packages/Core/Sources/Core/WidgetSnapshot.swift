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
    /// A bottle's volume in mL, 0 if none was logged. Nil: unknown.
    public internal(set) var amount: Double?
    /// Nil: unknown.
    public internal(set) var diaper: DiaperKind?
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
  /// `marks` has every entry since then, each with what it adds. In the distant future if this isn't
  /// known. Nil if marks may even be missing: after a push, until the app has the entries.
  let countsFrom: Date?
  public let recent: [Recent]?
  public let marks: [Mark]?
  public let volumeUnit: VolumeUnit?
  public let practice: Bool?
  private static let recentLimit = 5
  private static let markLimit = 48

  /// Builds through 2836 wrote a day's totals, and marks without what each adds.
  private enum OldKeys: String, CodingKey { case today }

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
    let hadTotals = try decoder.container(keyedBy: OldKeys.self).contains(.today)
    countsFrom =
      try fields.decodeIfPresent(Date.self, forKey: .countsFrom)
      ?? (hadTotals ? .distantFuture : nil)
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
    countsFrom = nil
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

  public init(
    summary: Summary, generatedAt: Date, preference: EstimatePreference, calendar: Calendar,
    volumeUnit: VolumeUnit = .milliliters, practice: Bool = false, readsAll: Bool = true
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

    let details = Self.details(summary: summary, date: generatedAt)
    countsFrom =
      readsAll && details.isComplete ? DayLineWindow(now: generatedAt).start : .distantFuture
    recent = details.recent
    marks = details.marks
    lastFeed = details.lastFeed
  }

  private struct Details {
    let recent: [Recent]
    let marks: [Mark]
    let isComplete: Bool
    let lastFeed: LastFeed?
  }

  private static func details(summary: Summary, date: Date) -> Details {
    var rows: [Recent] = []
    let window = DayLineWindow(now: date).start...date
    var isComplete = true
    var marks: [Mark] = []
    var latest: LastFeed?
    for entry in summary.entries {
      guard let mark = Mark(entry.value) else { continue }
      if latest == nil, mark.kind != .diaper, mark.date == summary.lastFeedStart {
        latest = LastFeed(
          date: mark.date, kind: mark.kind == .bottle ? .bottle : .nursing, side: mark.side,
          amount: mark.amount == 0 ? nil : mark.amount)
      }

      // Timeline pins open sessions first. Recent rows use start times instead.
      if !entry.value.isRunning, window.contains(mark.date), marks.count < markLimit {
        marks.append(mark)
      } else if !entry.value.isRunning, mark.date >= window.lowerBound {
        // Too many, or from a phone whose clock is ahead: due later, and then it would be missing.
        isComplete = false
      }
      let index = rows.firstIndex { $0.date < mark.date } ?? rows.endIndex
      if index < recentLimit {
        rows.insert(Recent(date: mark.date, kind: mark.kind), at: index)
        if rows.count > recentLimit { rows.removeLast() }
      }
    }
    return Details(
      recent: rows, marks: marks.reversed(), isComplete: isComplete, lastFeed: latest)
  }

  public func visibleMarks(now: Date) -> [Mark] {
    let window = DayLineWindow(now: now).start...now
    if let marks { return marks.filter { window.contains($0.date) } }
    return (recent ?? []).reversed().compactMap { row in
      guard window.contains(row.date),
        !(row.kind == .nursing && row.date == runningFeedStart)
      else { return nil }
      return Mark(date: row.date, kind: row.kind, side: nil)
    }
  }

  public func visibleEstimate(now: Date) -> Date? {
    guard let nextFeedAround else { return nil }
    let window = DayLineWindow(now: now)
    return window.showsEstimate(nextFeedAround, running: runningFeedStart) ? nextFeedAround : nil
  }
}
