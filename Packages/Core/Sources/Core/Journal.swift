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
}

/// Share one journal per file. Its parent directory must be dedicated to the journal.
public actor Journal {
  private static let maximumLineBytes = 4096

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

    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: RecordKey.self)
      let legacy = !keys.contains(.version) && !keys.contains(.id) && !keys.contains(.kind)
      if legacy && keys.contains(.nursingStopID) {
        events = try TimersStopped(from: decoder).stops
      } else {
        events = [try CareEvent(from: decoder)]
      }
    }
  }

  private let url: URL
  private let now: @Sendable () -> Date
  private let readBack: @Sendable (URL, UInt64) throws -> Data

  public init(url: URL, now: @escaping @Sendable () -> Date = Date.init) {
    self.url = url
    self.now = now
    self.readBack = Self.readSuffix
  }

  init(url: URL, readBack: @escaping @Sendable (URL, UInt64) throws -> Data) {
    self.url = url
    self.now = Date.init
    self.readBack = readBack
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

  public func append(_ event: CareEvent, expecting value: Entry? = nil) throws {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    guard !history.events.contains(where: { $0.id == event.id }) else {
      throw JournalError.duplicateEvent
    }
    try validate(event, expecting: value, events: history.events)
    try write([event], after: bytes, at: history.offset)
  }

  public func skippedLineCount() throws -> Int {
    try prepareFile()
    return try Self.replay(Data(contentsOf: url)).skipped
  }

  private func validate(_ event: CareEvent, expecting value: Entry?, events: [CareEvent]) throws {
    lazy var timeline = Timeline(events: events)
    lazy var summary = Summary(timeline: timeline)
    lazy var currentTime = CareEvent.roundedDate(now())
    switch event.kind {
    case .growth(let measurement):
      guard measurement.isValid else { throw JournalError.invalidGrowth }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .note(let text):
      guard NoteText.normalized(text) == text else { throw JournalError.invalidNote }
      guard event.date <= currentTime else { throw JournalError.invalidCorrection(.inFuture) }
    case .correction(let id, let replacement, _):
      if let value, timeline.entries.first(where: { $0.id == id })?.value != value {
        throw JournalError.invalidCorrection(.entryChanged)
      }
      let error = CorrectionValidator.validate(
        entryID: id, replacement: replacement, timeline: timeline, now: currentTime)
      if let error { throw JournalError.invalidCorrection(error) }
    case .nursingStart:
      guard summary.openNursing == nil else { throw JournalError.invalidNursingTransition }
    case .nursingStop(let startID), .nursingSwitch(let startID, _):
      guard let open = summary.openNursing, open.id == startID else {
        throw JournalError.invalidNursingTransition
      }
      if case .nursingStop = event.kind, event.date < open.date {
        throw JournalError.invalidNursingTransition
      }
    case .pumpStart:
      guard summary.openPump == nil else { throw JournalError.invalidPumpTransition }
    case .pumpStop(let startID):
      guard let open = summary.openPump, open.id == startID, event.date >= open.date else {
        throw JournalError.invalidPumpTransition
      }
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
  }

  /// Stops only the sessions observed by the caller, committing a pair atomically.
  public func stopObserved(nursingID: UUID?, pumpID: UUID?, at date: Date) throws -> [CareEvent] {
    try prepareFile()
    let bytes = try Data(contentsOf: url)
    let history = try Self.replay(bytes)
    let summary = Summary(events: history.events)
    var stops: [CareEvent] = []
    if let open = summary.openNursing, open.id == nursingID {
      let stop = CareEvent(date: date, kind: .nursingStop(startID: open.id))
      guard stop.date >= open.date else { throw JournalError.invalidNursingTransition }
      stops.append(stop)
    }
    if let open = summary.openPump, open.id == pumpID {
      let stop = CareEvent(date: date, kind: .pumpStop(startID: open.id))
      guard stop.date >= open.date else { throw JournalError.invalidPumpTransition }
      stops.append(stop)
    }
    if !stops.isEmpty { try write(stops, after: bytes, at: history.offset) }
    return stops
  }

  private func write(_ events: [CareEvent], after bytes: Data, at offset: Int) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    var lines = Data()
    for event in events {
      let line = try encoder.encode(event)
      guard line.count <= Self.maximumLineBytes else { throw JournalError.lineTooLong }
      lines.append(line)
      lines.append(0x0A)
    }

    // Both stops need independent v2 lines, but a crash must not commit only one.
    if events.count > 1 {
      var options: Data.WritingOptions = .atomic
      #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
      #endif
      try (bytes.prefix(offset) + lines).write(to: url, options: options)
    }
    let writer = try FileHandle(forWritingTo: url)
    defer { try? writer.close() }
    if events.count == 1 {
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
  private struct Replay {
    var events: [CareEvent] = []
    var offset = 0
    var skipped = 0
  }

  // Foundation accepts trailing commas. Ignore punctuation inside quoted strings.
  private static func hasTrailingComma(_ line: Data) -> Bool {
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
        case 0x20, 0x09, 0x0D: continue
        case 0x7D, 0x5D: if comma { return true }
        default: break
        }
        quoted = byte == 0x22
        comma = byte == 0x2C
      }
    }
    return false
  }

  private static func replay(_ data: Data) throws -> Replay {
    let decoder = JSONDecoder()
    var history = Replay(offset: data.startIndex)
    for end in data.indices where data[end] == 0x0A {
      let line = data[history.offset..<end]
      guard line.count <= maximumLineBytes, !hasTrailingComma(line) else {
        throw JournalError.corrupted
      }
      do {
        // JSONDecoder does not validate escapes or numbers in unused fields.
        _ = try JSONSerialization.jsonObject(with: line)
        history.events += try decoder.decode(Record.self, from: line).events
      } catch is CareEvent.Unsupported {
        history.skipped += 1
      } catch {
        throw JournalError.corrupted
      }
      history.offset = end + 1
    }
    return history
  }

  private func prepareFile() throws {
    guard url.isFileURL else { throw JournalError.invalidLocation }
    let manager = FileManager.default
    let directory = url.deletingLastPathComponent()
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard
      try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        == .typeDirectory
    else { throw JournalError.invalidLocation }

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

    if !manager.fileExists(atPath: url.path) {
      #if os(iOS)
        try Data().write(
          to: url,
          options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
      #else
        try Data().write(to: url, options: .withoutOverwriting)
      #endif
    }
    let attributes = try manager.attributesOfItem(atPath: url.path)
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
