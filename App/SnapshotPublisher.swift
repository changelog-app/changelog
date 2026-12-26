import Combine
import Core
import Foundation
import Synchronization
import WidgetKit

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

  private struct Projection: Sendable {
    let summary: Core.Summary
    /// Nil keeps the widget from trusting another phone's content.
    let revision: UUID?
    /// False if the journal has an entry only a newer build can read.
    let readsAll: Bool

    init(summary: Core.Summary, revision: UUID?, newerEntries: NewerEntries?) {
      (self.summary, self.revision) = (summary, revision)
      readsAll = newerEntries == NewerEntries.none
    }
  }

  private final class PublicationGate: Sendable {
    let activeErases = Mutex(0)
    let last = Mutex<Projection?>(nil)
  }

  private let gate = PublicationGate()
  private static let reloadPending = Mutex(false)
  static let disabled = Self(write: { _ in }, reload: {}, enabled: false)

  let write: @Sendable (WidgetSnapshot) throws -> Void
  var writePhone: @Sendable (PhoneWidgetState) throws -> Void = { _ in }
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
    writePhone: {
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
      gate.last.withLock { $0 = nil }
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

  /// The store can be ahead of it: a save that ends right after a merge loads the merged entries.
  /// False too while a publication waits in the queue.
  func shows(_ history: JournalRead) -> Bool {
    guard enabled else { return true }
    return gate.last.withLock {
      $0?.revision == history.events.revision
        && $0?.readsAll == (history.newerEntries == .none)
    }
  }

  /// Left out, `newerEntries` is unknown and totals hide.
  func publish(_ events: [CareEvent], newerEntries: NewerEntries? = nil) {
    enqueue {
      writeSnapshot(
        .init(
          summary: Core.Summary(events: events), revision: events.revision,
          newerEntries: newerEntries),
        generatedAt: .now)
    }
  }

  func publish(_ snapshot: RestoredSnapshot) {
    enqueue {
      let history = snapshot.history
      writeSnapshot(
        .init(
          summary: snapshot.summary, revision: history.events.revision,
          newerEntries: history.newerEntries),
        generatedAt: .now)
    }
  }

  func republishPreferences(
    _ summary: Core.Summary?, newerEntries: NewerEntries?, generatedAt: Date
  ) {
    let projection = summary.map {
      Projection(summary: $0, revision: nil, newerEntries: newerEntries)
    }
    enqueue { writeSnapshot(projection, generatedAt: generatedAt, preferencesOnly: true) }
  }

  func publishTimers(
    _ events: [CareEvent], localWrite: CareEvent? = nil, merged: Bool = false,
    realAuthor: UUID? = nil
  ) {
    guard enabled else { return }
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
    guard enabled, !PhoneErase.blocked else { return }
    gate.activeErases.withLock { count in
      if count == 0 { queue.async(execute: write) }
    }
  }

  private func writeSnapshot(
    _ projection: Projection?, generatedAt: Date, preferencesOnly: Bool = false
  ) {
    let projection = gate.activeErases.withLock { count -> Projection? in
      guard count == 0 else { return nil }
      return gate.last.withLock { latest in
        // A shortcut or merge can publish before the store projects its result.
        if preferencesOnly { return latest ?? projection }
        latest = projection
        return projection
      }
    }
    guard let projection, !PhoneErase.blocked else { return }
    let settings = preferences()
    let snapshot = WidgetSnapshot(
      summary: projection.summary, generatedAt: generatedAt, preference: settings.estimate,
      calendar: .current, volumeUnit: settings.volumeUnit, readsAll: projection.readsAll)
    do {
      // First: a snapshot with an entry nobody else has must never look shared.
      try writePhone(
        PhoneWidgetState(
          summary: projection.summary, revision: projection.revision,
          estimate: settings.estimate, volumeUnit: settings.volumeUnit))
      try write(snapshot)
      reload()
    } catch {
      // The widget is derived data. A failed write must not change the journal result.
    }
  }
}
