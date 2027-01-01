import Foundation

extension WidgetSnapshot {
  /// What this phone's widget shows after asking about its shared log.
  ///
  /// Another phone's content counts only if the log has all this phone knows, except a timer
  /// running here. Then it also stands in for a lost snapshot.
  /// - Parameters:
  ///   - answer: Nil: none came.
  ///   - known: The newest upload at this phone's last catch-up.
  ///   - shared: The entries here that the log had then. Nil if it lacked one a widget shows.
  /// - Returns: Nil if this phone has nothing to show.
  public static func showing(
    _ answer: LogWidgetAnswer?, known: UUID?, shared: UUID?, local: Self?, phone: PhoneWidgetState?
  ) -> Self? {
    guard let answer, let upload = answer.upload else { return local }
    let newer = upload != known
    let asks = newer || local == nil
    let box = answer.content.flatMap { content in answer.uploadedAt.map { (content, $0) } }
    if asks, let phone, let shared, phone.revision == shared, let (content, date) = box {
      return Self(content: content, changedAt: date, phone: phone)
    }
    guard newer, var local else { return local }
    local.countsFrom = nil
    return local
  }

  private init(content: WidgetContent, changedAt: Date, phone: PhoneWidgetState) {
    func date(_ milliseconds: Int64) -> Date {
      Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
    let running = phone.nursingStart
    let feed = content.feed.map {
      LastFeed(date: date($0.at), kind: $0.kind, side: $0.side, amount: $0.milliliters)
    }
    if let running, feed.map({ !Self.isLater($0.date, running) }) ?? true {
      lastFeed = LastFeed(date: running, kind: .nursing, side: phone.nursingSide, amount: nil)
    } else {
      lastFeed = feed
    }
    lastFeedStart = lastFeed?.date
    runningFeedStart = running
    runningFeedSide = phone.nursingSide
    lastDiaper = content.diaper.map { date($0.at) }
    lastDiaperKind = content.diaper?.kind
    marks = content.marks.map {
      Mark(
        date: date($0.at), kind: $0.kind, side: $0.side, amount: $0.milliliters, diaper: $0.diaper)
    }
    countsFrom = content.complete == true ? date(content.since) : .distantFuture
    recent = nil
    volumeUnit = phone.volumeUnit
    practice = false
    generatedAt = changedAt

    func around(_ minutes: Int) -> Date? {
      feed?.date.addingTimeInterval(Double(minutes) * 60)
    }
    switch phone.estimate {
    case .fixed(let minutes) where running == nil: nextFeedAround = around(minutes)
    case .automatic(let fallback) where running == nil:
      let learned = content.estimate.flatMap { fallback >= $0.fromMinutes ? date($0.at) : nil }
      nextFeedAround = learned ?? around(fallback)
    case .off, .fixed, .automatic: nextFeedAround = nil
    }
  }

  private static func isLater(_ lhs: Date, _ rhs: Date) -> Bool {
    (CareEvent.milliseconds(lhs) ?? 0) > (CareEvent.milliseconds(rhs) ?? 0)
  }
}

/// What the server says about an encrypted log's widgets.
public struct LogWidgetAnswer: Equatable, Sendable {
  /// The log's newest upload. Nil: none yet.
  public let upload: UUID?
  public let uploadedAt: Date?
  /// Covers that upload. Nil: none does, or this phone can't open it.
  public let content: WidgetContent?

  public init(upload: UUID?, uploadedAt: Date?, content: WidgetContent?) {
    self.upload = upload
    self.uploadedAt = uploadedAt
    self.content = content
  }
}
