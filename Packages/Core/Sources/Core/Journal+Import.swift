import Foundation

extension Journal {
  /// Preview never prepares, creates, or changes the live file.
  public func previewImport(_ file: HuckleberryFile) throws -> HuckleberryPreview {
    let history = try Self.replay(importBytes())
    let pending = try pendingImport(file.entries, history: history)
    if !pending.isEmpty {
      let stamped = stamp(pending.flatMap(\.events), history: history)
      for event in stamped.events { _ = try Self.line(for: event) }
    }
    return HuckleberryPreview(
      file: file, pending: pending, alreadyImported: file.entries.count - pending.count)
  }

  /// Recheck the preview's IDs and intervals in the same actor turn as the verified swap.
  @discardableResult
  public func confirmImport(_ preview: HuckleberryPreview) throws -> Int {
    let bytes = try importBytes()
    let history = try Self.replay(bytes)
    let pending = try pendingImport(preview.pending, history: history)
    guard !pending.isEmpty else { return 0 }

    let stamped = stamp(pending.flatMap(\.events), history: history)
    let tail = bytes[history.offset...]
    var candidate = bytes.prefix(history.offset)
    for event in stamped.events {
      candidate.append(try Self.line(for: event))
      candidate.append(0x0A)
    }
    candidate.append(tail)
    try prepareDirectory()
    try installVerified(candidate, events: history.events + stamped.events)
    checkpoint(stamped)
    return pending.count
  }

  private func importBytes() throws -> Data {
    guard !isolatedPractice, url.isFileURL else { throw JournalError.invalidLocation }
    do {
      try Self.verifyProtection(at: url)
    } catch let error as CocoaError {
      guard [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) else { throw error }
      return Data()
    }
    return try Data(contentsOf: url)
  }

  private func pendingImport(
    _ entries: [ImportedEntry], history: Replay
  ) throws -> [ImportedEntry] {
    guard history.skipped == 0 else { throw JournalError.unsupportedHistory }
    var known: [UUID: CareEvent] = [:]
    var targets = Set<UUID>()
    for event in history.events {
      guard known.updateValue(event, forKey: event.id) == nil else {
        throw JournalError.restoreConflict
      }
      switch event.kind {
      case .nursingStop(let id), .nursingSwitch(let id, _), .pumpStop(let id),
        .pumpAmount(let id, _), .stopUndone(let id), .correction(let id, _, _):
        targets.insert(id)
      default: break
      }
    }
    var pending: [ImportedEntry] = []
    var spans = [ImportSpan]()
    for entry in entries {
      var matches = 0
      for event in entry.events {
        if let existing = known[event.id] {
          guard Self.matchesImport(existing, event) else { throw JournalError.restoreConflict }
          matches += 1
        } else {
          // A held stop or edit would change the imported entry on arrival.
          guard !targets.contains(event.id) else { throw JournalError.restoreConflict }
          known[event.id] = event
        }
      }
      guard matches != entry.events.count else { continue }
      // Never graft a missing half of an imported pair onto an existing session.
      guard matches == 0 else { throw JournalError.restoreConflict }
      let value = try validateImport(entry.events)
      if let span = ImportSpan(value, incoming: true) { spans.append(span) }
      pending.append(entry)
    }
    if !spans.isEmpty {
      let timeline = Timeline(events: history.events, now: now())
      spans += timeline.entries.compactMap { ImportSpan($0.value, incoming: false) }
      try ImportSpan.checkOverlaps(spans)
    }
    return pending
  }

  private static func matchesImport(_ stored: CareEvent, _ imported: CareEvent) -> Bool {
    if stored == imported { return true }
    // Older CSV imports used pounds. Compare only that root in grams, never display precision.
    guard case .growth(let measurement) = stored.kind, measurement.weight?.unit == .pounds,
      measurement.length == nil, measurement.headCircumference == nil
    else { return false }
    return stored.canonicalizingGrowth == imported
  }

  private func validateImport(_ events: [CareEvent]) throws -> Entry {
    guard let root = events.first, events.allSatisfy(Self.hasSafePayload) else {
      throw JournalError.restoreConflict
    }
    switch root.kind {
    case .nursingStart(let side):
      guard events.count == 2, case .nursingStop(root.id) = events[1].kind else {
        throw JournalError.invalidNursingTransition
      }
      // A paired historical feed is never visible as a live timer.
      let value = Entry.nursing(start: root.date, end: events[1].date, side: side)
      if let error = CorrectionValidator.validateTimes(
        value, excluding: root.id, timeline: Timeline(events: []), now: CareEvent.roundedDate(now())
      ) {
        throw JournalError.invalidCorrection(error)
      }
      return value
    case .bottle, .diaper, .growth, .note, .pump:
      guard events.count == 1 else { throw JournalError.restoreConflict }
      _ = try validate(root, expecting: nil, events: [])
      return Timeline.rootValue(root)
    default: throw JournalError.restoreConflict
    }
  }
}

/// Check whole batches without building a fresh timeline for each row.
private struct ImportSpan {
  let interval: CorrectionValidator.SessionInterval
  let incoming: Bool

  init?(_ value: Entry, incoming: Bool) {
    guard let interval = CorrectionValidator.interval(value), interval.start != interval.end else {
      return nil
    }
    self.interval = interval
    self.incoming = incoming
  }

  func extends(_ current: Self?) -> Bool {
    guard let current else { return true }
    guard let end = current.interval.end else { return false }
    return interval.end.map { $0 > end } ?? true
  }

  static func checkOverlaps(_ spans: [Self]) throws {
    for kind in [CorrectionError.overlapsNursing, .overlapsPump] {
      let group = spans.filter { $0.interval.conflict == kind }
      var latestEnd: Self?
      var latestIncomingEnd: Self?
      for span in group.sorted(by: { $0.interval.start < $1.interval.start }) {
        // Existing sessions may already overlap after a sync. Reject only new overlaps.
        let prior = span.incoming ? latestEnd : latestIncomingEnd
        if prior?.interval.overlaps(span.interval) == true {
          throw JournalError.invalidCorrection(kind)
        }
        if span.extends(latestEnd) { latestEnd = span }
        if span.incoming && span.extends(latestIncomingEnd) { latestIncomingEnd = span }
      }
    }
  }
}
