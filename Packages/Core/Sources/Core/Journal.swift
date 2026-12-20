import Foundation

public enum JournalError: Error, Equatable {
  case invalidLocation
  case protectionUnavailable
  case duplicateEvent
  case invalidNursingTransition
  case invalidGrowth, invalidNote
  case invalidPumpTransition
  case invalidStopUndo
  case invalidCorrection(CorrectionError)
  case verificationFailed
  case corrupted, lineTooLong
  case unsupportedHistory, restoreConflict
}

/// `alreadyStopped`: the session ended elsewhere first; nothing was written (sync-design §3.4).
public enum AppendOutcome: Equatable, Sendable {
  case saved
  case alreadyStopped(by: UUID?, at: Date)  // swiftlint:disable:this identifier_name
}

/// Share one journal per file. Its parent directory must be dedicated to the journal.
public actor Journal {
  static let maximumLineBytes = 4096

  private struct TimersStopped: Decodable {
    let date: Date
    let nursingStartID: UUID
    let pumpStartID: UUID
    let nursingStopID: UUID
    let pumpStopID: UUID

    var stops: [CareEvent] {
      [
        CareEvent(legacyID: nursingStopID, date: date, kind: .nursingStop(startID: nursingStartID)),
        CareEvent(legacyID: pumpStopID, date: date, kind: .pumpStop(startID: pumpStartID)),
      ]
    }

  }

  private enum RecordKey: String, CodingKey {
    case version = "v"
    case id, kind, nursingStopID
  }
  private struct Record: Decodable {
    let events: [CareEvent]
    let legacy: Bool

    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: RecordKey.self)
      legacy = !keys.contains(.version)
      if legacy && !keys.contains(.id) && !keys.contains(.kind) && keys.contains(.nursingStopID) {
        events = try TimersStopped(from: decoder).stops
      } else {
        events = [try CareEvent(from: decoder)]
      }
    }
  }

  let url: URL
  let now: @Sendable () -> Date
  let readBack: @Sendable (URL, UInt64) throws -> Data
  let isolatedPractice: Bool
  let staged: StagedWrite

  public init(url: URL, now: @escaping @Sendable () -> Date = Date.init) {
    self.init(url: url, now: now, staged: StagedWrite())
  }

  init(url: URL, readBack: @escaping @Sendable (URL, UInt64) throws -> Data) {
    self.url = url
    self.now = Date.init
    self.readBack = readBack
    self.isolatedPractice = false
    self.staged = StagedWrite()
  }

  init(url: URL, now: @escaping @Sendable () -> Date, staged: StagedWrite) {
    self.url = url
    self.now = now
    self.readBack = Self.readSuffix
    self.isolatedPractice = false
    self.staged = staged
  }

  init(practiceURL: URL, readBack: (@Sendable (URL, UInt64) throws -> Data)?) {
    self.url = practiceURL
    self.now = Date.init
    self.readBack = readBack ?? Self.readSuffix
    self.isolatedPractice = true
    self.staged = StagedWrite()
  }

  public func load(recovering event: CareEvent? = nil) throws -> [CareEvent] {
    try prepareFile()
    if event != nil {
      // A failed append can leave readable bytes that have not reached storage.
      let writer = try FileHandle(forWritingTo: url)
      defer { try? writer.close() }
      try writer.synchronize()
    }
    let events = try Self.replay(Data(contentsOf: url)).events
    if let event, events.contains(where: { $0.id == event.id && $0 != event }) {
      throw JournalError.verificationFailed
    }
    return events
  }

  /// Check and write share one actor turn, serialized with every other write, merge included.
  @discardableResult
  public func append(_ event: CareEvent, expecting value: Entry? = nil) throws -> AppendOutcome {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    guard !history.events.contains(where: { $0.id == event.id }) else {
      throw JournalError.duplicateEvent
    }
    if let outcome = try validate(event, expecting: value, events: history.events) {
      return outcome
    }
    let stamped = stamp([event], history: history)
    try write(stamped.events, after: bytes, at: history.offset)
    checkpoint(stamped)
    return .saved
  }

  /// A past feed is two ordinary events, validated and committed as one write.
  public func appendPastFeed(start: CareEvent, stop: CareEvent) throws {
    guard case .nursingStart(let side) = start.kind,
      case .nursingStop(let startID) = stop.kind, startID == start.id, start.by == stop.by
    else { throw JournalError.invalidNursingTransition }
    guard start.date < stop.date else { throw JournalError.invalidCorrection(.endBeforeStart) }
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    guard start.id != stop.id,
      !history.events.contains(where: { $0.id == start.id || $0.id == stop.id })
    else { throw JournalError.duplicateEvent }
    let currentTime = now()
    let timeline = Timeline(events: history.events, now: currentTime)
    if let issue = CorrectionValidator.logSessionIssue(
      .nursing(start: start.date, end: stop.date, side: side),
      timeline: timeline, now: CareEvent.roundedDate(currentTime))
    {
      throw JournalError.invalidCorrection(issue.error)
    }
    let stamped = stamp([start, stop], history: history)
    try write(stamped.events, after: bytes, at: history.offset)
    checkpoint(stamped)
  }

  public func skippedLineCount() throws -> Int {
    try prepareFile()
    return try Self.replay(Data(contentsOf: url)).skipped
  }

  /// Throws for invalid writes; returns an outcome when the write must not happen.
  func validate(
    _ event: CareEvent, expecting value: Entry?, events: [CareEvent], restoring: Bool = false
  ) throws -> AppendOutcome? {
    lazy var timeline = Timeline(events: events, now: now())
    lazy var currentTime = CareEvent.roundedDate(now())
    switch event.kind {
    case .growth(let measurement):
      guard restoring ? measurement.isValidForRestore : measurement.isValid else {
        throw JournalError.invalidGrowth
      }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .note(let text):
      guard NoteText.normalized(text) == text else { throw JournalError.invalidNote }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .correction(let id, let replacement, _):
      if let value, timeline.entries.first(where: { $0.id == id })?.value != value {
        throw JournalError.invalidCorrection(.entryChanged)
      }
      let error = CorrectionValidator.validate(
        entryID: id, replacement: replacement, timeline: timeline, now: currentTime,
        restoring: restoring)
      if let error { throw JournalError.invalidCorrection(error) }
    case .nursingStart, .pumpStart:
      _ = try timeline.transition(event.kind)
      if !restoring {
        try validateNewStart(event, timeline: timeline, now: currentTime)
      }
    case .nursingStop, .nursingSwitch, .pumpStop:
      return try timeline.transition(event.kind)
    case .pumpAmount(let target, let amount):
      guard timeline.acceptsPumpAmount(target: target), amount.value > 0 else {
        throw JournalError.invalidPumpTransition
      }
    case .pump(let amount, let duration):
      if let amount, amount.value <= 0 { throw JournalError.invalidPumpTransition }
      let error = CorrectionValidator.validateTimes(
        .pump(end: event.date, amount: amount, duration: duration),
        excluding: event.id, timeline: timeline, now: currentTime)
      if let error { throw JournalError.invalidCorrection(error) }
    case .stopUndone(let id):
      guard let open = timeline.undoReplacement(stopID: id),
        CorrectionValidator.validate(
          entryID: open.id, replacement: open.value, timeline: timeline, now: currentTime) == nil
      else { throw JournalError.invalidStopUndo }
    default: break
    }
    return nil
  }

  private func validateNewStart(_ event: CareEvent, timeline: Timeline, now: Date) throws {
    if let error = CorrectionValidator.validateTimes(
      Timeline.rootValue(event), excluding: event.id, timeline: timeline, now: now)
    {
      throw JournalError.invalidCorrection(error)
    }
  }

  /// Stops only the sessions observed by the caller, committing a pair atomically.
  public func stopObserved(nursingID: UUID?, pumpID: UUID?, at date: Date) throws -> [CareEvent] {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    let open = Timeline(events: history.events, now: now()).openSessions
    var stops: [CareEvent] = []
    if let id = nursingID, open.contains(where: { $0.id == id && $0.kind == .nursing }) {
      stops.append(CareEvent(date: date, kind: .nursingStop(startID: id)))
    }
    if let id = pumpID, open.contains(where: { $0.id == id && $0.kind == .pumping }) {
      stops.append(CareEvent(date: date, kind: .pumpStop(startID: id)))
    }
    guard !stops.isEmpty else { return [] }
    let stamped = stamp(stops, history: history)
    try write(stamped.events, after: bytes, at: history.offset)
    checkpoint(stamped)
    return stamped.events
  }

  private func write(_ events: [CareEvent], after bytes: Data, at offset: Int) throws {
    var lines = Data()
    for event in events {
      lines.append(try Self.line(for: event))
      lines.append(0x0A)
    }
    try commit(lines, decodingTo: events, after: bytes, at: offset, atomically: events.count > 1)
  }

  static func line(for event: CareEvent) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let line = try encoder.encode(event)
    guard line.count <= maximumLineBytes else { throw JournalError.lineTooLong }
    return line
  }

  /// Appends complete lines at `offset`, dropping any torn tail, then verifies bytes and events.
  func commit(
    _ lines: Data, decodingTo events: [CareEvent], after bytes: Data, at offset: Int,
    atomically: Bool
  ) throws {
    // A multi-event write must not leave only part of the batch on disk.
    if atomically {
      var options: Data.WritingOptions = .atomic
      #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
      #endif
      try (bytes.prefix(offset) + lines).write(to: url, options: options)
    }
    let writer = try FileHandle(forWritingTo: url)
    defer { try? writer.close() }
    if !atomically {
      if offset < bytes.count { try writer.truncate(atOffset: UInt64(offset)) }
      try writer.seek(toOffset: UInt64(offset))
      try writer.write(contentsOf: lines)
    }
    try writer.synchronize()

    let stored = try readBack(url, UInt64(offset))
    guard stored == lines, (try? Self.replay(stored).events) == events else {
      throw JournalError.verificationFailed
    }
  }

  private static func readSuffix(url: URL, offset: UInt64) throws -> Data {
    let reader = try FileHandle(forReadingFrom: url)
    defer { try? reader.close() }
    try reader.seek(toOffset: offset)
    return try reader.readToEnd() ?? Data()
  }
}

extension Journal {
  struct Line {
    let bytes: Data
    /// `nil`: valid but unsupported, kept verbatim and skipped.
    let events: [CareEvent]?
    let legacy: Bool
  }

  struct Replay {
    var events: [CareEvent] = []
    var offset = 0
    var skipped = 0
    var lines: [Line] = []
  }

  // Foundation accepts trailing commas. Ignore punctuation inside quoted strings.
  static func hasTrailingComma(_ line: Data) -> Bool {
    var quoted = false
    var escaped = false
    var comma = false
    for byte in line {
      if quoted {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          quoted = false
        }
      } else {
        switch byte {
        case 0x20, 0x09, 0x0D, 0x0A: continue
        case 0x7D, 0x5D: if comma { return true }
        default: break
        }
        quoted = byte == 0x22
        comma = byte == 0x2C
      }
    }
    return false
  }

  /// One complete line, newline excluded. Merge applies the same rule to remote lines.
  static func classify(_ line: Data) throws -> (events: [CareEvent]?, legacy: Bool) {
    guard line.count <= maximumLineBytes, !hasTrailingComma(line) else {
      throw JournalError.corrupted
    }
    do {
      // JSONDecoder does not validate escapes or numbers in unused fields.
      _ = try JSONSerialization.jsonObject(with: line)
      let record = try JSONDecoder().decode(Record.self, from: line)
      return (record.events, record.legacy)
    } catch is CareEvent.Unsupported {
      return (nil, false)
    } catch {
      throw JournalError.corrupted
    }
  }

  static func replay(_ data: Data) throws -> Replay {
    var history = Replay(offset: data.startIndex)
    for end in data.indices where data[end] == 0x0A {
      let bytes = data[history.offset..<end]
      let line = try classify(bytes)
      if let events = line.events { history.events += events } else { history.skipped += 1 }
      history.lines.append(Line(bytes: bytes, events: line.events, legacy: line.legacy))
      history.offset = end + 1
    }
    return history
  }

  func prepareDirectory() throws {
    guard url.isFileURL else { throw JournalError.invalidLocation }
    let manager = FileManager.default
    let directory = url.deletingLastPathComponent()
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard
      try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        == .typeDirectory
    else { throw JournalError.invalidLocation }

    if isolatedPractice { try checkPracticeFiles(in: directory) }

    #if canImport(Darwin)
      let existing = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
      if existing.isExcludedFromBackup == true {
        var backupDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try backupDirectory.setResourceValues(values)
        backupDirectory.removeAllCachedResourceValues()
        guard
          try backupDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            .isExcludedFromBackup != true
        else { throw JournalError.protectionUnavailable }
      }
    #endif
    // The shared journal actor owns this path. Remove only an abandoned restore file.
    if manager.fileExists(atPath: stageURL.path) {
      guard
        try manager.attributesOfItem(atPath: stageURL.path)[.type] as? FileAttributeType
          == .typeRegular
      else { throw JournalError.invalidLocation }
      try manager.removeItem(at: stageURL)
    }
    try? StagedWrite.removeStrayTemps(in: directory)
    removeExpiredUpgradeCopies(in: directory)
  }

  static func createEmptyFile(at url: URL) throws {
    var options: Data.WritingOptions = .withoutOverwriting
    #if os(iOS)
      options.insert(.completeFileProtectionUntilFirstUserAuthentication)
    #endif
    try Data().write(to: url, options: options)
  }

  func prepareFile() throws {
    try prepareDirectory()
    if !FileManager.default.fileExists(atPath: url.path) {
      try Self.createEmptyFile(at: url)
    }
    try Self.verifyProtection(at: url)
  }

  static func verifyProtection(at url: URL) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw JournalError.invalidLocation
    }
    #if os(iOS)
      #if targetEnvironment(simulator)
        // Simulators without a keybag may omit the protection attribute.
        if attributes[.protectionKey] == nil { return }
      #endif
      guard
        attributes[.protectionKey] as? FileProtectionType
          == .completeUntilFirstUserAuthentication
      else { throw JournalError.protectionUnavailable }
    #endif
  }
}
