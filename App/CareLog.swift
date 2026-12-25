import Combine
import Core
import Foundation
import Synchronization
import WidgetKit

#if canImport(UIKit)
  import UIKit
#endif

#if DEBUG && targetEnvironment(simulator)
  final class SyntheticSaveScenario: Sendable {
    enum Fault { case beforeAppend, afterAppend }

    static let current = SyntheticSaveScenario(arguments: ProcessInfo.processInfo.arguments)
    let journal: Journal
    let keepSavedBanner: Bool
    private let backdateNursingStart: Bool
    private let fault: Mutex<Fault?>

    private init?(arguments: [String]) {
      guard arguments.contains("-syntheticJournal") else { return nil }
      keepSavedBanner = arguments.contains("-syntheticKeepSavedBanner")
      journal = Journal(
        url: FileManager.default.temporaryDirectory.appending(path: "\(UUID())/events.jsonl"))
      backdateNursingStart = arguments.contains("-syntheticThreeMinuteFeed")
      let options = zip(arguments, arguments.dropFirst())
      if options.contains(where: { $0 == ("-syntheticSaveFailure", "diaper") }) {
        fault = Mutex(.beforeAppend)
      } else if options.contains(where: { $0 == ("-syntheticUnconfirmedWrite", "diaper") }) {
        fault = Mutex(.afterAppend)
      } else {
        fault = Mutex(nil)
      }
    }

    func takeFault(for event: CareEvent, in target: Journal) -> Fault? {
      guard target === journal, case .diaper = event.kind else { return nil }
      return fault.withLock { pending in
        defer { pending = nil }
        return pending
      }
    }

    func eventDate(_ date: Date, for kind: CareEvent.Kind, in target: Journal) -> Date {
      guard target === journal, backdateNursingStart, case .nursingStart = kind else { return date }
      return date.addingTimeInterval(-180)
    }
  }
#endif

enum CareJournal {
  static let shared = Journal(
    url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "CareJournal/events.jsonl"))

  static func prepareForEdits(_ journal: isolated Journal) throws {
    if journal === shared { try journal.upgradeGrowthStorage() }
  }
}

enum CommitResult: Equatable, Sendable {
  case saved
  case alreadyRunning(CareEvent)
  case notRunning
  case feedChanged
  /// The session ended first elsewhere (sync-design §3.4); nothing was written.
  case alreadyStopped(by: UUID?, at: Date)  // swiftlint:disable:this identifier_name
  case invalidEntry(CorrectionError)
  case needsFirstUnlock
  case notConfirmed
}

struct SnapshotPublisher: Sendable {
  struct Preferences: Equatable, Sendable {
    let interval: Int?
    let mode: String?
    let lastFixed: Int?
    let volumeUnit: VolumeUnit

    var estimate: EstimatePreference {
      .decode(interval: interval, mode: mode, lastFixed: lastFixed)
    }
  }

  private final class PublicationGate: Sendable {
    let activeErases = Mutex(0)
    let lastSummary = Mutex<Core.Summary?>(nil)
  }

  private let gate = PublicationGate()
  private static let reloadPending = Mutex(false)
  static let disabled = Self(write: { _ in }, reload: {}, enabled: false)

  let write: @Sendable (WidgetSnapshot) throws -> Void
  var reload: @Sendable () -> Void
  var preferences: @Sendable () -> Preferences = {
    Self.preferences(in: .standard)
  }
  private(set) var enabled = true
  var queue = DispatchQueue(label: "Changelog.widget-publication", qos: .utility)

  static func preferences(in defaults: UserDefaults) -> Preferences {
    let unit = defaults.string(forKey: "bottleVolumeUnit").flatMap(VolumeUnit.init(rawValue:))
    return Preferences(
      interval: defaults.object(forKey: "nextFeedIntervalMinutes") as? Int,
      mode: defaults.string(forKey: "nextFeedEstimateMode"),
      lastFixed: defaults.object(forKey: "nextFeedLastFixedMinutes") as? Int,
      volumeUnit: unit ?? .milliliters)
  }

  func observePreferenceChanges(
    _ changed: @escaping @MainActor @Sendable () -> Void
  ) -> AnyCancellable? {
    guard enabled else { return nil }
    let changes: AnyPublisher<Preferences, Never> = NotificationCenter.default
      .publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main)
      .map { (_: Notification) -> Preferences in preferences() }
      .eraseToAnyPublisher()
    return changes.prepend(preferences()).removeDuplicates().dropFirst()
      .sink { (_: Preferences) in MainActor.assumeIsolated { changed() } }
  }

  static let live = Self(
    write: {
      guard !PhoneErase.blocked else { return }
      try CareWidgetFile.write($0)
    },
    reload: requestReload)

  static func reloadNow() {
    reloadWidgets { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
  }

  static func reloadWidgets(_ reload: (String) -> Void) {
    reload(CareWidgetFile.kind)
    reload(CareWidgetFile.nextFeedKind)
    reload(CareWidgetFile.quickLogKind)
  }

  func finishPublication() async {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume() }
    }
    await FeedTimers.drain()
  }

  func pausePublication() {
    gate.activeErases.withLock {
      $0 += 1
      gate.lastSummary.withLock { $0 = nil }
    }
  }

  func resumePublication() {
    gate.activeErases.withLock { $0 -= 1 }
  }

  private static func requestReload() {
    let scheduled = reloadPending.withLock { pending in
      defer { pending = true }
      return pending
    }
    guard !scheduled else { return }
    live.queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
      reloadPending.withLock { $0 = false }
      reloadNow()
    }
  }

  func publish(_ events: [CareEvent]) {
    enqueue { writeSnapshot(Core.Summary(events: events), generatedAt: .now) }
  }

  func publish(_ summary: Core.Summary) {
    enqueue { writeSnapshot(summary, generatedAt: .now) }
  }

  func republishPreferences(_ summary: Core.Summary?, generatedAt: Date) {
    enqueue { writeSnapshot(summary, generatedAt: generatedAt, preferencesOnly: true) }
  }

  func publishTimers(
    _ events: [CareEvent], localWrite: CareEvent? = nil, merged: Bool = false,
    realAuthor: UUID? = nil
  ) {
    guard enabled, !PhoneErase.blocked else { return }
    #if DEBUG && targetEnvironment(simulator)
      // In-app screenshot tours exercise journal timers without SpringBoard consent UI.
      if ProcessInfo.processInfo.arguments.contains("-qaInAppTimersOnly") { return }
    #endif
    gate.activeErases.withLock { count in
      if count == 0 {
        let start = localWrite.flatMap {
          FeedTimerPlan.Projection.localStart(after: $0, in: events)
        }
        FeedTimers.reconcile(
          events, localStart: SyncPolicy.realDataEnabled ? start : nil, merged: merged,
          realAuthor: realAuthor)
      }
    }
  }

  private func enqueue(_ write: @escaping @Sendable () -> Void) {
    guard enabled else { return }
    gate.activeErases.withLock { count in
      if count == 0 { queue.async(execute: write) }
    }
  }

  private func writeSnapshot(
    _ summary: Core.Summary?, generatedAt: Date, preferencesOnly: Bool = false
  ) {
    let projection = gate.activeErases.withLock { count -> Core.Summary? in
      guard count == 0 else { return nil }
      return gate.lastSummary.withLock { latest in
        // A shortcut or merge can publish before the store projects its result.
        if preferencesOnly { return latest ?? summary }
        latest = summary
        return summary
      }
    }
    guard let projection else { return }
    let settings = preferences()
    let snapshot = WidgetSnapshot(
      summary: projection, generatedAt: generatedAt, preference: settings.estimate,
      calendar: .current, volumeUnit: settings.volumeUnit)
    do {
      try write(snapshot)
      reload()
    } catch {
      // The widget is derived data. A failed write must not change the journal result.
    }
  }
}

enum CareLog {
  /// Simulator UI tests may backdate a synthetic save; every other build keeps `date`.
  static func eventDate(_ date: Date, for kind: CareEvent.Kind, in journal: Journal) -> Date {
    #if DEBUG && targetEnvironment(simulator)
      return SyntheticSaveScenario.current?.eventDate(date, for: kind, in: journal) ?? date
    #else
      return date
    #endif
  }

  static func saveBottle(
    amount: Volume?, milk: MilkType?, at date: Date = Date(), journal: isolated Journal,
    publisher: SnapshotPublisher = .live, author: UUID? = nil,
    protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable
  ) async -> CommitResult {
    do {
      return try saveBottleVerified(
        (amount, milk), at: date, journal: journal, publisher: publisher, author: author)
    } catch {
      let available = await protectedDataAvailable()
      return needsFirstUnlock(error, protectedDataAvailable: available)
        ? .needsFirstUnlock : .notConfirmed
    }
  }

  static func saveBottleVerified(
    _ bottle: (amount: Volume?, milk: MilkType?), at date: Date, journal: isolated Journal,
    publisher: SnapshotPublisher, author: UUID?
  ) throws -> CommitResult {
    try CareJournal.prepareForEdits(journal)
    let choice = try bottle.milk ?? Core.Summary(events: journal.load()).lastMilkType
    try journal.append(
      CareEvent(date: date, kind: .bottle(amount: bottle.amount, milk: choice), by: author))
    _ = try? load(journal: journal, publisher: publisher)
    return .saved
  }

  static func stopObserved(
    nursingID: UUID?, pumpID: UUID?, at date: Date, journal: isolated Journal,
    publisher: SnapshotPublisher, author: UUID? = nil
  ) throws -> [CareEvent] {
    try CareJournal.prepareForEdits(journal)
    let stops = try journal.stopObserved(
      nursingID: nursingID, pumpID: pumpID, at: date, author: author)
    if !stops.isEmpty { _ = try? load(journal: journal, publisher: publisher) }
    return stops
  }

  // Enqueue in journal order so a later shortcut save cannot be overwritten.
  static func load(
    journal: isolated Journal, recovering event: CareEvent? = nil, publisher: SnapshotPublisher?,
    localWrite: CareEvent? = nil
  ) throws -> [CareEvent] {
    let events = try journal.load(recovering: event)
    if event.map(events.contains) ?? true {
      publisher?.publish(events)
      if journal === CareJournal.shared { publisher?.publishTimers(events, localWrite: localWrite) }
    }
    return events
  }

  static func commit(
    _ event: CareEvent, expecting value: Entry? = nil, journal: isolated Journal,
    publisher: SnapshotPublisher = .live,
    protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable
  ) async -> CommitResult {
    do {
      return try commitVerified(event, expecting: value, journal: journal, publisher: publisher)
    } catch {
      let available = await protectedDataAvailable()
      return needsFirstUnlock(error, protectedDataAvailable: available)
        ? .needsFirstUnlock : .notConfirmed
    }
  }

  static func commitVerified(
    _ event: CareEvent, expecting value: Entry? = nil, journal: isolated Journal,
    publisher: SnapshotPublisher
  ) throws -> CommitResult {
    do {
      try CareJournal.prepareForEdits(journal)
      #if DEBUG && targetEnvironment(simulator)
        let fault = SyntheticSaveScenario.current?.takeFault(for: event, in: journal)
        if fault == .beforeAppend { return .notConfirmed }
      #endif
      let outcome = try journal.append(event, expecting: value)
      #if DEBUG && targetEnvironment(simulator)
        if fault == .afterAppend { return .notConfirmed }
      #endif
      if case .alreadyStopped(let author, let end) = outcome {
        return .alreadyStopped(by: author, at: end)
      }
      _ = try? load(journal: journal, publisher: publisher, localWrite: event)
      return .saved
    } catch JournalError.invalidCorrection(let reason) {
      return .invalidEntry(reason)
    } catch JournalError.invalidGrowth {
      return .invalidEntry(.invalidGrowth)
    } catch JournalError.invalidNote {
      return .invalidEntry(.invalidNote)
    } catch JournalError.invalidNursingTransition {
      // Stay on the journal actor so another entry cannot change the reason for rejection.
      guard let open = try Core.Summary(events: journal.load()).openNursing else {
        return .notRunning
      }
      if case .nursingStart = event.kind { return .alreadyRunning(open) }
      return .feedChanged
    } catch JournalError.invalidPumpTransition {
      guard let open = try Core.Summary(events: journal.load()).openPump else {
        return .notRunning
      }
      if case .pumpStart = event.kind { return .alreadyRunning(open) }
      return .feedChanged
    } catch JournalError.invalidStopUndo {
      return .feedChanged
    }
  }

  @MainActor static func protectedDataAvailable() -> Bool {
    #if canImport(UIKit)
      UIApplication.shared.isProtectedDataAvailable
    #else
      true
    #endif
  }

  static func needsFirstUnlock(_ error: any Error, protectedDataAvailable: Bool) -> Bool {
    guard !protectedDataAvailable else { return false }
    let error = error as NSError
    if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError, isAccessDenied(cause) {
      return true
    }
    return isAccessDenied(error)
  }

  private static func isAccessDenied(_ error: NSError) -> Bool {
    switch (error.domain, error.code) {
    case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue),
      (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
      (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
      return true
    default:
      return false
    }
  }
}
