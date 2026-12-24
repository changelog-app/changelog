import Foundation

extension WidgetSnapshot {
  /// Care times as the server holds them. `generatedAt` is when the log last changed there.
  init(serverFeed: Date?, serverDiaper: Date?, changedAt: Date) {
    self.init(
      practiceRunningFeedStart: nil, lastFeedStart: serverFeed, lastDiaper: serverDiaper,
      generatedAt: changedAt, practice: false)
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
