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
  /// Totals can't be right until the app has the entries: leave them out.
  public static func merging(remote: Self, known: Self?, local: Self?) -> Self {
    guard let local, local.practice != true else {
      return Self(
        serverFeed: remote.lastFeedStart, serverDiaper: remote.lastDiaper,
        changedAt: remote.generatedAt)
    }
    if let known, remote.generatedAt < known.generatedAt.addingTimeInterval(0.001) { return local }
    return Self(
      correcting: local,
      feed: latest(remote.lastFeedStart, known?.lastFeedStart, local.lastFeedStart),
      diaper: latest(remote.lastDiaper, known?.lastDiaper, local.lastDiaper),
      changedAt: remote.generatedAt)
  }

  private init(correcting local: Self, feed: Date?, diaper: Date?, changedAt: Date) {
    let sameFeed = Self.same(feed, local.lastFeedStart)
    let sameDiaper = Self.same(diaper, local.lastDiaper)
    // An entry later than the latest one was removed or moved on another device.
    func stillLogged(_ kind: RecentKind, _ date: Date) -> Bool {
      (kind == .diaper ? diaper : feed).map { date < $0.addingTimeInterval(0.001) } ?? false
    }
    runningFeedStart = local.runningFeedStart
    runningFeedSide = local.runningFeedSide
    runningPumpStart = local.runningPumpStart
    lastFeedStart = feed
    lastFeed = sameFeed ? local.lastFeed : nil
    lastDiaper = diaper
    lastDiaperKind = sameDiaper ? local.lastDiaperKind : nil
    let moved = feed.flatMap { feed in
      local.lastFeedStart.map { feed.timeIntervalSince($0) }
    }
    nextFeedAround =
      sameFeed
      ? local.nextFeedAround
      : moved.flatMap { local.nextFeedAround?.addingTimeInterval($0) }
    today = nil
    // The server doesn't say whether a new feed was nursing or a bottle. Never guess its mark.
    let added = sameDiaper ? nil : diaper
    marks = local.marks.map { marks in
      let new = added.map { Mark(date: $0, kind: .diaper, side: nil) }
      return (marks.filter { stillLogged($0.kind, $0.date) } + [new].compactMap(\.self))
        .sorted { $0.date < $1.date }
    }
    recent = local.recent.map { rows in
      let new = added.map { Recent(date: $0, kind: .diaper) }
      return (rows.filter { stillLogged($0.kind, $0.date) } + [new].compactMap(\.self))
        .sorted { $0.date > $1.date }
    }
    volumeUnit = local.volumeUnit
    practice = local.practice
    generatedAt = max(changedAt, local.generatedAt)
  }

  private static func latest(_ server: Date?, _ known: Date?, _ mine: Date?) -> Date? {
    if same(server, known) { return mine }  // Nobody else changed it.
    if same(mine, known) { return server }  // Nothing of ours is waiting.
    return [server, mine].compactMap(\.self).max()
  }

  /// The server keeps milliseconds.
  private static func same(_ lhs: Date?, _ rhs: Date?) -> Bool {
    guard let lhs, let rhs else { return lhs == nil && rhs == nil }
    return abs(lhs.timeIntervalSince(rhs)) < 0.001
  }
}
