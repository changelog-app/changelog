import Foundation

extension Journal {
  /// Decoded lines and the bytes they came from. Memory only.
  struct ReplayCache {
    /// Complete lines only, without a torn tail.
    let bytes: Data
    let history: Replay
  }

  /// The whole file, as often as someone asks.
  func contents() throws -> Data {
    try Report.timed(.readJournal) {
      let bytes = try Data(contentsOf: url)
      Report.size(.bytes, bytes.count)
      return bytes
    }
  }

  /// Same result as `replay`, but decodes only lines after the bytes it already knows. Any other
  /// difference decodes the whole file again. A later line's `bytes` don't share `data`'s indices.
  func replayed(_ data: Data) throws -> Replay {
    reads += 1
    return try Report.timed(.decodeJournal) { try decoded(data) }
  }

  private func decoded(_ data: Data) throws -> Replay {
    guard let cache = replayCache, data.prefix(cache.bytes.count) == cache.bytes else {
      replayCache = nil
      let history = try Self.replay(data)
      Report.size(.lines, history.lines.count)
      replayCache = ReplayCache(bytes: data.prefix(history.offset), history: history)
      return history
    }
    // A copy: a slice would keep the whole file's buffer alive for each saved line.
    let added = try Self.replay(Data(data.dropFirst(cache.bytes.count)))
    Report.size(.lines, added.lines.count)
    guard added.offset > 0 else { return cache.history }
    var history = cache.history
    history.events += added.events
    history.lines += added.lines
    history.skipped += added.skipped
    history.offset += added.offset
    replayCache = ReplayCache(bytes: data.prefix(history.offset), history: history)
    return history
  }

  struct FoldCache {
    let events: [CareEvent]
    let timeline: Timeline
  }

  /// Same result as `Timeline(events:)`. Folds only entries with events added since the last call.
  public func timeline(of events: [CareEvent]) -> Timeline {
    Report.timed(.foldJournal) {
      let timeline = folded(events)
      Report.size(.entries, timeline.entries.count)
      return timeline
    }
  }

  private func folded(_ events: [CareEvent]) -> Timeline {
    var timeline: Timeline?
    if let cache = foldCache, events.starts(with: cache.events) {
      let added = Array(events.dropFirst(cache.events.count))
      if added.isEmpty { return cache.timeline }
      timeline = cache.timeline.adding(added, to: cache.events)
    }
    let folded = timeline ?? Timeline(events: events)
    foldCache = FoldCache(events: events, timeline: folded)
    return folded
  }

  /// Same result as `Timeline(events:now:)`: the clock matters only to a quarantined correction. No step of its own in
  /// reports: only some kinds of entry need it to be checked.
  func timeline(of events: [CareEvent], now: Date) -> Timeline {
    let nowMs = CareEvent.milliseconds(now)
    let quarantined = events.contains { event in
      guard case .correction = event.kind, let nowMs else { return false }
      return HybridClock.isQuarantined(event.hlc, nowMs: nowMs)
    }
    return quarantined ? Timeline(events: events, now: now) : folded(events)
  }

  /// An erased journal must not stay in memory.
  public func dropCaches() {
    replayCache = nil
    foldCache = nil
  }
}
