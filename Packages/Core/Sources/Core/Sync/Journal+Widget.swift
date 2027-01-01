import Foundation

/// What this phone tells other phones' widgets, and whether the log has all its own shows.
extension Journal {
  /// What widgets show once these entries are in the log too. Nil if this phone can't tell: it
  /// misses some of the log, or has another version of it.
  func widgetContent(_ scope: SyncScope, sending ids: Set<UUID> = []) throws -> WidgetContent? {
    let state = try scopedState(scope)
    guard state.maySendBox else { return nil }
    let history = try replayed(verifiedJournalBytes())
    guard history.newerEntries == .none else { return nil }
    let inLog = state.confirmed.union(ids)
    return WidgetContent(
      events: history.events.filter { inLog.contains($0.id) }, now: now(), calendar: .current)
  }

  /// The log's newest upload when this phone last caught up. `shared` names the entries here if the
  /// log had all a widget shows of them.
  func knownWidget(_ scope: SyncScope) throws -> (upload: UUID?, shared: UUID?)? {
    let state = try scopedState(scope)
    guard state.cursor != nil || state.lastSync != nil else { return nil }
    let history = try replayed(verifiedJournalBytes())
    let events = history.events
    let inLog = state.confirmed.subtracting(state.conflicts)
    let confirmed = events.filter { inLog.contains($0.id) }
    let now = now()
    // Compare what widgets show, not lists of what waits: an entry that was never sent, a failed
    // save and a reopened session count too. A note doesn't, and neither does a timer running here.
    // The others still have a reopened session as finished, and can make a pump a feed.
    let running = Set(Timeline(events: confirmed, now: now).openSessions.map(\.id))
    let reopened = Timeline(events: events).openSessions.contains {
      inLog.contains($0.id) && !running.contains($0.id)
    }
    // Content leaves out what doesn't fit or isn't due yet. Compare those too.
    let start = DayLineWindow(now: now).start
    func marks(_ events: [CareEvent]) -> [WidgetSnapshot.Mark] {
      WidgetContent.finished(events).entries.compactMap { .init($0) }
        .filter { $0.date >= start }
    }
    let shared =
      history.newerEntries == .none && !reopened && marks(events) == marks(confirmed)
      && WidgetContent(events: events, now: now, calendar: .current)
        == WidgetContent(events: confirmed, now: now, calendar: .current)
    return (state.cursor?.id, shared ? events.revision : nil)
  }
}
