import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

extension GrowthMeasurement {
  // Old writers checked weight in pounds, not grams. A valid old weight can overflow in grams.
  var isValidForRestore: Bool {
    if let weight {
      guard weight.value > 0, weight.value.isFinite, weight.value(in: .pounds).isFinite else {
        return false
      }
    }
    let lengths = [length, headCircumference].compactMap { $0 }
    return (weight != nil || !lengths.isEmpty)
      && lengths.allSatisfy { $0.value > 0 && $0.value(in: .centimeters).isFinite }
  }
}

extension Journal {
  var stageURL: URL {
    url.deletingLastPathComponent().appendingPathComponent(
      ".\(url.lastPathComponent).restore-stage")
  }

  /// Merge complete histories without reordering either source's corrections or timer operations.
  @discardableResult
  public func restore(_ events: [CareEvent]) throws -> Int {
    // Imported backups may contain real entries; practice sync accepts synthetic data only.
    guard !isolatedPractice else { throw JournalError.invalidLocation }
    try prepareDirectory()
    var bytes = Data()
    if FileManager.default.fileExists(atPath: url.path) {
      try Self.verifyProtection(at: url)
      bytes = try Data(contentsOf: url)
    }

    let history = try Self.replay(bytes)
    guard history.skipped == 0 else { throw JournalError.unsupportedHistory }
    // A backup must stand on its own. Local entries cannot supply missing correction or stop targets.
    let events = Timeline.targetsFirst(events)
    try validateRestoreHistory(events)
    let merged = try Self.merge(Timeline.targetsFirst(history.events), events)
    let inserted = merged.count - history.events.count
    guard inserted > 0 else { return 0 }
    if !history.events.isEmpty {
      let local = Set(history.events.map(\.id))
      let incoming = Set(events.map(\.id))
      try validateRestoreHistory(merged) { first, second in
        (local.contains(first) && local.contains(second))
          || (incoming.contains(first) && incoming.contains(second))
      }
    }

    // A v1 combined stop represents two events with one indivisible line.
    var originalLines: [UUID: Range<Int>] = [:]
    for line in history.lines {
      let range = line.bytes.startIndex..<(line.bytes.endIndex + 1)
      for (index, event) in (line.events ?? []).enumerated() {
        originalLines[event.id] = index == 0 ? range : range.upperBound..<range.upperBound
      }
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    var staged = Data()
    for event in merged {
      if let range = originalLines[event.id] {
        staged.append(bytes[range])
      } else {
        let line = try BackupEvent.journalLine(event, encoder: encoder)
        staged.append(line)
        staged.append(0x0A)
      }
    }
    staged.append(bytes[history.offset...])
    try installVerified(staged, events: merged)
    return inserted
  }

  private func validateRestoreHistory(
    _ events: [CareEvent], sharedHistory: (UUID, UUID) -> Bool = { _, _ in true }
  ) throws {
    var prefix: [CareEvent] = []
    for event in events {
      guard Self.hasSafePayload(event) else { throw JournalError.restoreConflict }
      do {
        switch event.kind {
        case .nursingStart, .pumpStart:
          // Sync can record concurrent starts. Preserve them, but don't introduce a race
          // between unrelated histories during restore.
          let kind: Timeline.SessionKind = event.kind.isNursingStart ? .nursing : .pumping
          let open = Timeline(events: prefix, now: now()).openSessions
          guard open.allSatisfy({ $0.kind != kind || sharedHistory($0.id, event.id) }) else {
            throw JournalError.restoreConflict
          }
        default:
          // An already-stopped outcome suppresses a new append, not a stored sync record.
          do {
            _ = try validate(event, expecting: nil, events: prefix, restoring: true)
          } catch {
            // Two phones can change one entry, or log overlapping ones, before either sees the
            // other. Each was valid where it was made: check it against what its author had of
            // this entry, and against entries from an unrelated history as before.
            let seen = Timeline.seen(by: event, in: prefix, unrelated: sharedHistory)
            guard seen.count < prefix.count else { throw error }
            _ = try validate(event, expecting: nil, events: seen, restoring: true)
          }
        }
      } catch {
        throw JournalError.restoreConflict
      }
      prefix.append(event)
    }
  }

  func installVerified(_ bytes: Data, events: [CareEvent]) throws {
    let stage = stageURL
    try Self.createEmptyFile(at: stage)
    defer { try? FileManager.default.removeItem(at: stage) }
    try Self.verifyProtection(at: stage)
    let writer = try FileHandle(forWritingTo: stage)
    do {
      try writer.write(contentsOf: bytes)
      try writer.synchronize()
      try writer.close()
    } catch {
      try? writer.close()
      throw error
    }
    let stored = try readBack(stage, 0)
    guard stored == bytes,
      try Self.replay(stored).events.elementsEqual(events, by: CareEvent.sameRecord)
    else {
      throw JournalError.verificationFailed
    }
    // POSIX rename atomically replaces the live inode on both Darwin and Linux.
    guard rename(stage.path, url.path) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }

  private static func merge(_ local: [CareEvent], _ incoming: [CareEvent]) throws -> [CareEvent] {
    var positions: [UUID: Int] = [:]
    for (index, event) in local.enumerated() {
      guard positions.updateValue(index, forKey: event.id) == nil else {
        throw JournalError.restoreConflict
      }
    }

    // Shared events anchor both histories. Between anchors, merge by time, keeping local ties.
    var result: [CareEvent] = []
    var localIndex = 0
    var importIndex = 0
    func mergeUntil(_ localEnd: Int, _ importEnd: Int) {
      while localIndex < localEnd || importIndex < importEnd {
        let takeLocal =
          localIndex < localEnd
          && (importIndex == importEnd || local[localIndex].date <= incoming[importIndex].date)
        if takeLocal {
          result.append(local[localIndex])
          localIndex += 1
        } else {
          result.append(incoming[importIndex])
          importIndex += 1
        }
      }
    }

    var seen = Set<UUID>()
    var anchors: [(local: Int, imported: Int)] = []
    for (index, event) in incoming.enumerated() {
      guard seen.insert(event.id).inserted else { throw JournalError.restoreConflict }
      guard let anchor = positions[event.id] else { continue }
      guard CareEvent.sameRecord(local[anchor], event) else { throw JournalError.restoreConflict }
      anchors.append((anchor, index))
    }
    guard anchors.count < incoming.count else { return local }
    // Phones store the same entries in different orders. Skip one this order already placed.
    for (anchor, index) in anchors {
      mergeUntil(max(anchor, localIndex), index)
      if anchor == localIndex {
        result.append(local[anchor])
        localIndex += 1
      }
      importIndex += 1
    }
    mergeUntil(local.count, incoming.count)
    return Timeline.targetsFirst(result)
  }

  static func hasSafePayload(_ event: CareEvent) -> Bool {
    func valid(_ volume: Volume?) -> Bool {
      guard let volume else { return true }
      return volume.value > 0 && volume.value.isFinite
    }
    func validPump(_ end: Date, _ volume: Volume?, _ duration: TimeInterval?) -> Bool {
      valid(volume) && (duration ?? 0) >= 0
        && CareEvent.milliseconds(end.addingTimeInterval(-(duration ?? 0))) != nil
    }
    guard CareEvent.milliseconds(event.date) != nil, event.hlc.counter >= 0 else { return false }
    switch event.kind {
    case .bottle(let amount, _): return valid(amount)
    case .pumpAmount(_, let amount): return valid(amount)
    case .pump(let amount, let duration): return validPump(event.date, amount, duration)
    case .correction(_, let replacement?, _):
      guard CareEvent.milliseconds(replacement.date) != nil else { return false }
      switch replacement {
      case .bottle(_, let amount, _): return valid(amount)
      case .pump(let end, let amount, let duration):
        return CareEvent.milliseconds(end) != nil && validPump(end, amount, duration)
      case .nursing(_, let end?, _): return CareEvent.milliseconds(end) != nil
      case .note(_, let text): return NoteText.normalized(text) == text
      default: return true
      }
    default: return true
    }
  }

}
