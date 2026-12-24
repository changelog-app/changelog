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

  /// Merge complete histories without rewriting existing records.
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
    try Self.validateBackupHistory(events)
    var merged = try Self.merge(history.events, events)
    let inserted = merged.count - history.events.count
    guard inserted > 0 else { return 0 }
    if !history.events.isEmpty {
      let local = Set(history.events.map(\.id))
      let incoming = Set(events.map(\.id))
      try Self.validateRestoreMerge(
        merged, localOnly: local.subtracting(incoming), incomingOnly: incoming.subtracting(local))
    }

    // A v1 combined stop represents two events with one indivisible line.
    var originalLines: [UUID: Range<Int>] = [:]
    for line in history.lines {
      let range = line.bytes.startIndex..<(line.bytes.endIndex + 1)
      for (index, event) in (line.events ?? []).enumerated() {
        originalLines[event.id] = index == 0 ? range : range.upperBound..<range.upperBound
      }
    }
    let splitsLegacyLine = merged.indices.dropFirst().contains { index in
      guard let range = originalLines[merged[index].id], range.isEmpty else { return false }
      return originalLines[merged[index - 1].id]?.upperBound != range.lowerBound
    }
    if splitsLegacyLine {
      merged = history.events + events.filter { originalLines[$0.id] == nil }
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

  static func validateBackupHistory(_ events: [CareEvent]) throws {
    var records: [UUID: CareEvent] = [:]
    for event in events {
      guard records.updateValue(event, forKey: event.id) == nil, hasSafePayload(event) else {
        throw JournalError.restoreConflict
      }
    }
    // Sync can deliver follow-ups before roots and concurrent writes in either order.
    // Check references and payloads, not whether each operation would be legal to append now.
    for event in events {
      switch event.kind {
      case .nursingStop(let id), .nursingSwitch(let id, _):
        guard case .nursingStart? = records[id]?.kind else { throw JournalError.restoreConflict }
      case .pumpStop(let id):
        guard records[id]?.kind == .pumpStart else { throw JournalError.restoreConflict }
      case .pumpAmount(let id, _):
        switch records[id]?.kind {
        case .pump?, .pumpStart?, .pumpStop?: break
        default: throw JournalError.restoreConflict
        }
      case .stopUndone(let id):
        switch records[id]?.kind {
        case .nursingStop?, .pumpStop?: break
        default: throw JournalError.restoreConflict
        }
      case .correction(let id, let replacement, let observed):
        guard let root = records[id], Timeline.isRoot(root.kind), !observed.contains(event.id)
        else {
          throw JournalError.restoreConflict
        }
        if let replacement {
          guard
            CorrectionValidator.replacementIssue(
              replacement, replacing: Timeline.rootValue(root), restoring: true) == nil
          else { throw JournalError.restoreConflict }
          if let end = CorrectionValidator.interval(replacement)?.end, end < replacement.date {
            throw JournalError.restoreConflict
          }
        }
      case .growth(let measurement):
        guard measurement.isValidForRestore else { throw JournalError.restoreConflict }
      case .note(let text):
        guard NoteText.normalized(text) == text else { throw JournalError.restoreConflict }
      default: break
      }
    }
  }

  private static func validateRestoreMerge(
    _ events: [CareEvent], localOnly: Set<UUID>, incomingOnly: Set<UUID>
  ) throws {
    guard !localOnly.isEmpty, !incomingOnly.isEmpty else { return }
    let entries = Timeline(events: events).entries
    // Keep overlaps already present on either phone. Do not create one between unrelated roots.
    for kind in [CorrectionError.overlapsNursing, .overlapsPump] {
      func spans(_ ids: Set<UUID>) -> [CorrectionValidator.SessionInterval] {
        entries.compactMap { entry in
          guard ids.contains(entry.id), let span = CorrectionValidator.interval(entry.value),
            span.conflict == kind, span.start != span.end
          else { return nil }
          return span
        }.sorted { $0.start < $1.start }
      }
      let local = spans(localOnly)
      let incoming = spans(incomingOnly)
      var index = 0
      for span in incoming {
        while index < local.count, let end = local[index].end, end <= span.start {
          index += 1
        }
        if index < local.count, span.overlaps(local[index]) {
          throw JournalError.restoreConflict
        }
      }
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
      guard
        CareEvent.sameRecord(local[anchor], event)
          || HuckleberryID.matchesIndependentImport(local[anchor], event)
      else { throw JournalError.restoreConflict }
      anchors.append((anchor, index))
    }
    guard anchors.count < incoming.count else { return local }
    for (anchor, index) in anchors {
      // Synced histories can have different arrival orders. The projection is order-free.
      guard anchor >= localIndex else {
        return local + incoming.filter { positions[$0.id] == nil }
      }
      mergeUntil(anchor, index)
      result.append(local[anchor])
      localIndex += 1
      importIndex += 1
    }
    mergeUntil(local.count, incoming.count)
    return result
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
