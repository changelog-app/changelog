import Core
import Foundation
import Synchronization

extension CareWidgetFile.Known {
  /// Builds through 2836 wrote `shared` without comparing each amount and diaper kind.
  private enum CodingKeys: String, CodingKey {
    case member, times
    case shared = "sharedInFull"
  }
}

enum CareWidgetFile {
  enum Mode: String, Codable { case real, practice, membershipPractice }
  struct Member: Codable, Equatable, Sendable {
    let user: UUID
    let log: UUID
    let join: UUID
  }
  struct Selection: Codable, Equatable {
    let mode: Mode
    var member: Member?
  }
  struct Fallback: Codable, Equatable {
    let member: Member
    let snapshot: WidgetSnapshot
    let hasPendingUploads: Bool
  }

  /// What the server held when this phone last caught up. Times only.
  struct Known: Codable, Equatable {
    let member: Member
    let times: WidgetSnapshot
    /// Names the entries here, if the server had all of them that a widget shows.
    let shared: UUID?
  }

  private static let selectionLock = NSLock()
  static let kind = "ChangelogCareTimes"
  static let nextFeedKind = "ChangelogNextFeed"
  static let quickLogKind = "ChangelogQuickLog"
  static let todayURL = URL(string: "changelog://today")!
  static var container: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.com.kivarsha.changelog")
  }

  static var hasContainer: Bool { container != nil }
  static var storeURL: URL? { container.map(directory(in:)) }
  static var demoSupport: URL? { container?.appending(path: "Library/Application Support") }

  static func demoProjection() throws -> DemoModeProjection {
    guard let demoSupport else { throw CocoaError(.fileReadNoPermission) }
    return try DemoModeProjection.read(in: demoSupport)
  }

  static func read() throws -> WidgetSnapshot? {
    try selectedSnapshot(in: container)
  }

  static func selectedSnapshot(
    in container: URL?, readReal: (URL?) throws -> WidgetSnapshot? = read(in:)
  ) throws -> WidgetSnapshot? {
    guard let container else { throw CocoaError(.fileReadNoPermission) }
    guard let selection = try selection(in: container) else { return nil }
    switch selection.mode {
    case .real: return try readReal(container)
    case .practice:
      return WidgetSnapshot(summary: Summary(events: []), generatedAt: .now, practice: true)
    case .membershipPractice:
      guard let member = selection.member else { return nil }
      return try fallback(for: member, in: container)?.snapshot
    }
  }

  // Keep the selection across snapshot erasure and real-journal shortcut writes.
  private static func modeURL(in container: URL) -> URL {
    container.appending(path: "Library/Application Support/WidgetMode/mode.json")
  }

  static func selection(in container: URL? = container) throws -> Selection? {
    let saved = try savedSelection(in: container)
    // Practice sharing is gone. That phone's widget shows its own entries again.
    if SyncPolicy.realDataEnabled, saved?.mode == .membershipPractice {
      return Selection(mode: .real)
    }
    return saved
  }

  private static func savedSelection(in container: URL?) throws -> Selection? {
    guard let container else { return nil }
    do {
      let data = try Data(contentsOf: modeURL(in: container))
      // Old membership selections have no account/log binding. Ignore their snapshots.
      if let mode = try? JSONDecoder().decode(Mode.self, from: data) {
        return Selection(mode: mode)
      }
      return try JSONDecoder().decode(Selection.self, from: data)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  @concurrent static func select(_ mode: Mode, reload: @Sendable () -> Void) async throws {
    try select(mode, in: container, reload: reload)
  }

  static func selectForPublication(_ mode: Mode, normalLaunch: Bool = false) throws -> Bool {
    try selectForPublication(mode, in: container, normalLaunch: normalLaunch)
  }

  static func select(_ mode: Mode, in container: URL?, reload: () -> Void) throws {
    if try selectForPublication(mode, in: container, normalLaunch: true) { reload() }
  }

  static func selectForPublication(
    _ mode: Mode, in container: URL?, normalLaunch: Bool = false
  ) throws -> Bool {
    try select(Selection(mode: mode), in: container, normalLaunch: normalLaunch)
  }

  static func selectMember(
    _ member: Member, practice: Bool = true, in container: URL? = container,
    normalLaunch: Bool = false
  ) throws -> Bool {
    try select(
      Selection(mode: practice ? .membershipPractice : .real, member: member), in: container,
      normalLaunch: normalLaunch)
  }

  static func selectUnresolvedMember(
    retaining member: Member?, in container: URL?, normalLaunch: Bool
  ) throws -> Bool {
    try select(
      Selection(mode: SyncPolicy.realDataEnabled ? .real : .membershipPractice),
      in: container, normalLaunch: normalLaunch,
      retaining: member)
  }

  private static func select(
    _ selection: Selection, in container: URL?, normalLaunch: Bool, retaining member: Member? = nil
  ) throws -> Bool {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    // A cold wake cannot undo a concurrent explicit demo selection.
    return try selectionLock.withLock {
      let previous: Selection?
      do {
        previous = try savedSelection(in: container)
      } catch is DecodingError where normalLaunch {
        previous = nil
      }
      let demo = previous?.mode == .practice || selection.mode == .practice
      if !normalLaunch && (previous == nil || demo) { return false }
      if let member, previous == Selection(mode: selection.mode, member: member) {
        return false
      }
      guard selection != previous else { return false }
      let url = modeURL(in: container)
      try prepareDirectory(url.deletingLastPathComponent())
      try JSONEncoder().encode(selection).write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    }
  }

  static func write(_ snapshot: WidgetSnapshot) throws {
    try write(snapshot, in: container)
  }

  static func erase() throws {
    try erase(in: container)
  }

  /// Forget everything this phone learned from a shared log's server.
  @discardableResult
  static func clearShared(in container: URL? = container) throws -> Bool {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    var cleared = false
    for name in ["practice.json", "shared.json"] {
      do {
        try FileManager.default.removeItem(at: directory(in: container).appending(path: name))
        cleared = true
      } catch CocoaError.fileNoSuchFile {}
    }
    return cleared
  }

  static func known(for member: Member, in container: URL? = container) throws -> Known? {
    let saved: Known? = try read(in: container, filename: "shared.json")
    return saved?.member == member ? saved : nil
  }

  /// Call once the local snapshot has these entries. A widget trusts it up to these times.
  static func writeKnown(_ known: Known, in container: URL? = container) throws -> Bool {
    if let saved = try? self.known(for: known.member, in: container), saved == known {
      return false
    }
    try write(known, in: container, filename: "shared.json")
    return true
  }

  static func writePractice(
    _ events: [CareEvent], for member: Member, hasPendingUploads: Bool,
    in container: URL? = container, now: Date = .now
  ) throws -> Bool {
    let previous = try? fallback(for: member, in: container)
    let summary = Summary(timeline: Timeline(events: events, now: now))
    if let previous, previous.hasPendingUploads == hasPendingUploads {
      let candidate = WidgetSnapshot(
        practiceSummary: summary, generatedAt: previous.snapshot.generatedAt)
      if candidate == previous.snapshot { return false }
    }
    try write(
      Fallback(
        member: member, snapshot: WidgetSnapshot(practiceSummary: summary, generatedAt: now),
        hasPendingUploads: hasPendingUploads), in: container,
      filename: "practice.json")
    return true
  }

  static func erase(in container: URL?) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    try selectionLock.withLock {
      do {
        guard try savedSelection(in: container)?.member != nil else { return }
      } catch is DecodingError {
        // An unreadable selection may still contain enrollment identifiers.
      }
      try LocalErase.remove(modeURL(in: container).deletingLastPathComponent())
    }
    try LocalErase.remove(directory(in: container))
  }

  private static func directory(in container: URL) -> URL {
    container.appending(
      path: "Library/Application Support/WidgetSnapshot", directoryHint: .isDirectory)
  }

  static func read(in container: URL?) throws -> WidgetSnapshot? {
    try read(in: container, filename: "snapshot.json")
  }

  static func fallback(for member: Member, in container: URL? = container) throws -> Fallback? {
    let saved: Fallback? = try read(in: container, filename: "practice.json")
    return saved?.member == member ? saved : nil
  }

  private static func read<T: Decodable>(in container: URL?, filename: String) throws -> T? {
    guard let container else { return nil }
    let url = directory(in: container).appending(path: filename)
    do {
      return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  static func write(_ snapshot: WidgetSnapshot, in container: URL?) throws {
    try write(snapshot, in: container, filename: "snapshot.json")
  }

  static func phone(in container: URL? = container) throws -> PhoneWidgetState? {
    try read(in: container, filename: "phone.json")
  }

  /// Call before `write(_:)`. Entries only the snapshot has would count as shared.
  static func write(_ phone: PhoneWidgetState, in container: URL? = container) throws {
    try write(phone, in: container, filename: "phone.json")
  }

  private static func write<T: Encodable>(
    _ snapshot: T, in container: URL?, filename: String
  ) throws {
    guard let container else { throw CocoaError(.fileWriteNoPermission) }
    let directory = directory(in: container)
    try prepareDirectory(directory)
    try JSONEncoder().encode(snapshot).write(
      to: directory.appending(path: filename),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private static func prepareDirectory(_ url: URL) throws {
    var directory = url
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }
}

struct QuickLogConfirmation: Codable, Equatable, Sendable {
  enum Action: Sendable { case bottle, wet, dirty, mixed }

  var bottle = 0
  var wet = 0
  var dirty = 0
  /// Optional: a file from a build without Mixed must still decode, or it is never deleted at expiry.
  var mixed: Int?
  var expiry: Date

  mutating func record(_ action: Action, at date: Date) {
    expiry = Date(
      timeIntervalSinceReferenceDate: ceil(date.timeIntervalSinceReferenceDate / 60) * 60 + 60)
    switch action {
    case .bottle: bottle += 1
    case .wet: wet += 1
    case .dirty: dirty += 1
    case .mixed: mixed = (mixed ?? 0) + 1
    }
  }

  func count(
    for action: Action, at date: Date, redacted: Bool, showsBackground: Bool
  ) -> Int {
    guard date < expiry, !redacted, showsBackground else { return 0 }
    switch action {
    case .bottle: return bottle
    case .wet: return wet
    case .dirty: return dirty
    case .mixed: return mixed ?? 0
    }
  }
}

extension CareWidgetFile {
  enum ConfirmationUpdate: Sendable {
    case read, clear
    case tap(QuickLogConfirmation.Action)
  }

  private final class ConfirmationRead: Sendable {
    let value = Mutex<QuickLogConfirmation?>(nil)
  }

  /// Re-read inside the writer claim: a timeline expiry can race the next app-process tap.
  @discardableResult
  static func confirmation(
    _ update: ConfirmationUpdate = .read, at date: Date = .now, in container: URL? = container
  ) -> QuickLogConfirmation? {
    guard let container else { return nil }
    let url = directory(in: container).appending(path: "confirmation.json")
    let result = ConfirmationRead()
    var error: NSError?
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(writingItemAt: url, options: [], error: &error) { @Sendable file in
      let saved = try? JSONDecoder().decode(QuickLogConfirmation.self, from: Data(contentsOf: file))
      let active = saved.flatMap { value in
        value.expiry > date
          && [value.bottle, value.wet, value.dirty, value.mixed ?? 0].allSatisfy {
            $0 >= 0 && $0 < Int.max
          } ? value : nil
      }
      switch update {
      case .read:
        if let saved, saved.expiry <= date { try? FileManager.default.removeItem(at: file) }
        result.value.withLock { $0 = active }
      case .clear:
        try? FileManager.default.removeItem(at: file)
        result.value.withLock { $0 = active }
      case .tap(let action):
        var next = active ?? QuickLogConfirmation(expiry: date)
        next.record(action, at: date)
        do {
          try prepareDirectory(file.deletingLastPathComponent())
          try JSONEncoder().encode(next).write(
            to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
          result.value.withLock { $0 = next }
        } catch {
          try? FileManager.default.removeItem(at: file)
        }
      }
    }
    return result.value.withLock { $0 }
  }
}
