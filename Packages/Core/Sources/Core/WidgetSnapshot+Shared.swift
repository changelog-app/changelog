import Foundation

extension WidgetSnapshot {
  /// Care times as the server holds them. `generatedAt` is when the log last changed there.
  init(serverFeed: Date?, serverDiaper: Date?, changedAt: Date) {
    self.init(
      practiceRunningFeedStart: nil, lastFeedStart: serverFeed, lastDiaper: serverDiaper,
      generatedAt: changedAt, practice: false)
  }

  /// What this phone's widget shows after asking the server.
  ///
  /// Another phone's `content` counts only if the server has all this phone knows, except a timer
  /// running here. Then it also stands in for a lost snapshot.
  /// - Parameters:
  ///   - known: What the server held when this phone last caught up.
  ///   - shared: The entries here that the server had then. Nil if it lacked one a widget shows.
  public static func showing(
    server: PracticeWidgetTimes, known: Self?, shared: UUID?, local: Self?,
    phone: PhoneWidgetState?,
    now: Date = .now, calendar: Calendar = .current
  ) -> Self {
    let remote = server.snapshot
    let newer = known.map { isLater(remote.generatedAt, $0.generatedAt) } ?? true
    let asks = newer || local == nil
    if asks, let phone, let shared, phone.revision == shared, let content = server.content {
      return Self(
        content: content, changedAt: remote.generatedAt, phone: phone, now: now, calendar: calendar)
    }
    return merging(
      remote: remote, known: known, local: local, automaticEstimate: phone?.isAutomatic ?? true)
  }

  private init(
    content: WidgetContent, changedAt: Date, phone: PhoneWidgetState, now: Date, calendar: Calendar
  ) {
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
    runningPumpStart = phone.pumpStart
    lastDiaper = content.diaper.map { date($0.at) }
    lastDiaperKind = content.diaper?.kind
    marks = content.marks.map {
      Mark(date: date($0.at), kind: $0.kind, side: $0.side)
    }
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

    // Another time zone's day can't be split again. An earlier day's totals are over.
    let day = date(content.day)
    guard calendar.startOfDay(for: content.published) == day else {
      today = nil
      return
    }
    var totals = Today(day: max(day, calendar.startOfDay(for: now)))
    if totals.day == day {
      totals.feeds = content.feeds
      totals.bottleTotal = content.bottleMilliliters
      totals.wet = content.wet
      totals.dirty = content.dirty
    }
    if let running, calendar.isDate(running, inSameDayAs: totals.day) { totals.feeds += 1 }
    today = totals
  }

  /// This phone's snapshot, corrected by times another device published since it last caught up.
  ///
  /// `known` is what the server held at that catch-up. Timers belong to this phone, so `remote`
  /// never touches them. The day line and the estimate stay, moved to the new last feed.
  /// Totals can't be right until the app has the entries: leave them out. Nor can a kind or an
  /// amount, because an edit can keep the time.
  /// - Parameter automaticEstimate: The estimate counts from a group of feeds, not the last one.
  public static func merging(
    remote: Self, known: Self?, local: Self?, automaticEstimate: Bool
  ) -> Self {
    guard let local, local.practice != true else {
      return Self(
        serverFeed: remote.lastFeedStart, serverDiaper: remote.lastDiaper,
        changedAt: remote.generatedAt)
    }
    if let known, !isLater(remote.generatedAt, known.generatedAt) { return local }
    return Self(
      correcting: local, remote: remote,
      feed: latest(remote.lastFeedStart, known?.lastFeedStart, local.lastFeedStart),
      diaper: latest(remote.lastDiaper, known?.lastDiaper, local.lastDiaper),
      automaticEstimate: automaticEstimate)
  }

  private init(
    correcting local: Self, remote: Self, feed: Date?, diaper: Date?, automaticEstimate: Bool
  ) {
    // Only an entry the server doesn't have yet is surely unchanged.
    let ownFeed = Self.same(feed, local.lastFeedStart) && !Self.same(feed, remote.lastFeedStart)
    let ownDiaper = Self.same(diaper, local.lastDiaper) && !Self.same(diaper, remote.lastDiaper)
    // An entry later than the latest one was removed or moved on another device.
    func stillLogged(_ kind: RecentKind, _ date: Date) -> Bool {
      (kind == .diaper ? diaper : feed).map { !Self.isLater(date, $0) } ?? false
    }
    runningFeedStart = local.runningFeedStart
    runningFeedSide = local.runningFeedSide
    runningPumpStart = local.runningPumpStart
    lastFeedStart = feed
    lastFeed = ownFeed ? local.lastFeed : nil
    lastDiaper = diaper
    lastDiaperKind = ownDiaper ? local.lastDiaperKind : nil
    nextFeedAround = feed.flatMap { feed in
      local.lastFeedStart.flatMap { last in
        let starts = (local.marks ?? []).filter { $0.kind != .diaper }.map(\.date) + [last, feed]
        let moves = !automaticEstimate || !FeedGroup.together(last, feed, in: starts)
        return local.nextFeedAround?.addingTimeInterval(moves ? feed.timeIntervalSince(last) : 0)
      }
    }
    today = nil
    // The server doesn't say whether a new feed was nursing or a bottle. Never guess its mark.
    func added(to diapers: [Date]) -> [Date] {
      [diaper].compactMap(\.self).filter { new in !diapers.contains { Self.same($0, new) } }
    }
    marks = local.marks.map { marks in
      let new = added(to: marks.filter { $0.kind == .diaper }.map(\.date))
      return
        (marks.filter { stillLogged($0.kind, $0.date) }
        + new.map { Mark(date: $0, kind: .diaper, side: nil) }).sorted { $0.date < $1.date }
    }
    recent = local.recent.map { rows in
      let new = added(to: rows.filter { $0.kind == .diaper }.map(\.date))
      return
        (rows.filter { stillLogged($0.kind, $0.date) }
        + new.map { Recent(date: $0, kind: .diaper) }).sorted { $0.date > $1.date }
    }
    volumeUnit = local.volumeUnit
    practice = local.practice
    generatedAt = max(remote.generatedAt, local.generatedAt)
  }

  private static func latest(_ server: Date?, _ known: Date?, _ mine: Date?) -> Date? {
    if same(server, known) { return mine }  // Nobody else changed it.
    if same(mine, known) { return server }  // Nothing of ours is waiting.
    return [server, mine].compactMap(\.self).max()
  }

  /// The server keeps milliseconds.
  private static func same(_ lhs: Date?, _ rhs: Date?) -> Bool {
    lhs.flatMap(CareEvent.milliseconds) == rhs.flatMap(CareEvent.milliseconds)
  }

  private static func isLater(_ lhs: Date, _ rhs: Date) -> Bool {
    (CareEvent.milliseconds(lhs) ?? 0) > (CareEvent.milliseconds(rhs) ?? 0)
  }
}
