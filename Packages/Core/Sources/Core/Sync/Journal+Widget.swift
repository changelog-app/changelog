import Foundation

/// What this phone tells the server about widgets, and whether the server knows all it shows.
extension Journal {
  /// Until published. Unrelated pending uploads do not block retries of the last verified projection.
  func scopedSummary(_ scope: SyncScope) throws -> (SyncSummary, UUID)? {
    let state = try scopedState(scope)
    guard let revision = state.summaryRevision, let stamp = state.summaryStamp else { return nil }
    return try (summary(scope, state: state, stamp: stamp), revision)
  }

  /// Goes up in the same request as the entries, so other phones' widgets have both even if iOS
  /// ends the app right after. The server checks that nobody else logged since `through`.
  func uploadSummary(_ scope: SyncScope, sending ids: Set<UUID>) throws -> SyncSummary? {
    guard !scope.practice else { return nil }
    var state = try scopedState(scope)
    var clock = HybridClock(last: state.summaryStamp ?? .init(wall: 0, counter: 0))
    let stamp = clock.tick(nowMs: CareEvent.milliseconds(now()) ?? 0)
    state.confirmed.formUnion(ids)
    return try summary(scope, state: state, stamp: stamp)
  }

  private func summary(
    _ scope: SyncScope, state: ScopedSyncState, stamp: CareEvent.HLC
  ) throws -> SyncSummary {
    let history = try Self.replay(verifiedJournalBytes())
    let events = history.events.filter { state.confirmed.contains($0.id) }
    let timeline = Timeline(events: events, now: now())
    let summary = Summary(timeline: timeline)
    let nursing = summary.openNursing
    // An entry this phone can't read or keep would be missing from the totals. Then no content goes
    // out at all, so none can claim to be complete.
    let isWhole =
      history.newerEntries == .none && !state.mustReread && state.clashes?.isEmpty != false
    let content =
      !scope.practice && isWhole
      ? WidgetContent(events: events, now: now(), calendar: .current) : nil
    return SyncSummary(
      lastFeedAtMs: summary.lastFeedStart.flatMap(CareEvent.milliseconds),
      lastDiaperAtMs: summary.lastDiaper.flatMap { CareEvent.milliseconds($0.date) },
      nursingSinceMs: nursing.flatMap { CareEvent.milliseconds($0.date) },
      nursingBy: nursing.flatMap { timeline.session($0.id)?.by },
      stamp: stamp, content: content, through: state.cursor?.id)
  }

  /// What the server held when this phone last caught up, in the terms a widget reads. `shared`
  /// names the entries here if the server had all a widget shows of them.
  func knownWidget(_ scope: SyncScope) throws -> (times: WidgetSnapshot, shared: UUID?)? {
    let state = try scopedState(scope)
    // Until our own times are published, the server still shows older ones.
    guard state.summaryRevision == nil, !state.mustReread else { return nil }
    let caughtUp: Date
    if let cursor = state.cursor {
      caughtUp = cursor.createdAt
    } else {
      // An empty log: whatever comes is new.
      guard state.lastSync != nil else { return nil }
      caughtUp = .distantPast
    }
    let history = try Self.replay(verifiedJournalBytes())
    let events = history.events
    let confirmed = events.filter { state.confirmed.contains($0.id) }
    let now = now()
    let summary = Summary(timeline: Timeline(events: confirmed, now: now))
    // The widget gets this time from the server in whole milliseconds, cut off.
    let micros = (caughtUp.timeIntervalSince1970 * 1_000_000).rounded()
    let times = WidgetSnapshot(
      serverFeed: summary.lastFeedStart, serverDiaper: summary.lastDiaper?.date,
      changedAt: Date(timeIntervalSince1970: (micros / 1000).rounded(.down) / 1000))
    // Compare what widgets show, not lists of what waits: an entry the log refused, a failed save
    // and a reopened session count too. A note doesn't, and neither does a timer running here.
    // The others still have a reopened session as finished, and can make a pump a feed.
    let running = Set(summary.openSessions.map(\.id))
    let reopened = Timeline(events: events).openSessions.contains {
      state.confirmed.contains($0.id) && !running.contains($0.id)
    }
    // Content leaves out what doesn't fit or isn't due yet. Compare those too.
    let start = DayLineWindow(now: now).start
    func marks(_ events: [CareEvent]) -> [WidgetSnapshot.Mark] {
      WidgetContent.finished(events).entries.compactMap { .init($0.value) }
        .filter { $0.date >= start }
    }
    let shared =
      history.newerEntries == .none && !reopened && marks(events) == marks(confirmed)
      && WidgetContent(events: events, now: now, calendar: .current)
        == WidgetContent(events: confirmed, now: now, calendar: .current)
    return (times, shared ? events.revision : nil)
  }
}
