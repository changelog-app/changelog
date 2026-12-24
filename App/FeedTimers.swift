import ActivityKit
import Core
import Foundation
import Synchronization

@MainActor
final class FeedTimerArrivals {
  private(set) var observation: Task<Void, Never>?

  func setForeground(_ foreground: Bool) {
    guard foreground else {
      observation?.cancel()
      observation = nil
      return
    }
    guard observation == nil else { return }
    observation = Task { await FeedTimers.observeArrivals() }
  }
}

extension PracticeLiveSync {
  @discardableResult
  func addPracticeEntry() async -> String? {
    await appendPractice(.diaper(.wet))
  }

  @discardableResult
  func addPracticeTimer(_ kind: CareEvent.Kind) async -> String? {
    switch kind {
    case .nursingStart, .nursingStop, .stopUndone: await appendPractice(kind)
    default: nil
    }
  }

  static func practiceSaveMessage(
    for kind: CareEvent.Kind, timer: FeedTimers.StartResult? = nil
  ) -> String? {
    let saved: String? =
      switch kind {
      case .diaper(.wet): "Wet diaper saved on this iPhone."
      case .nursingStart: "Practice feed started."
      case .nursingStop: "Practice feed stopped."
      case .stopUndone: "Practice feed resumed."
      default: nil
      }
    return saved.map { saved in timer.map { "\(saved) \($0.practiceNote)" } ?? saved }
  }
}

enum FeedTimers {
  typealias Timer = Activity<FeedTimerAttributes>
  private static let tail = Mutex<Task<Void, Never>?>(nil)
  private static let observed = Mutex<[String]>([])
  private static let pending = Mutex<[UUID: Set<UUID>]>([:])
  private static let results = Mutex<[UUID: StartResult]>([:])

  /// Latest local ActivityKit request for a practice session. The trial reports it on the page.
  enum StartResult: Equatable, Sendable {
    case started, disabled, notRequested
    case failed(String)
  }

  /// Result of the request a verified practice save queued; nil when the save starts no timer.
  /// Read once. Today saves never record one.
  static func startResult(after event: CareEvent, in events: [CareEvent]) async -> StartResult? {
    guard let id = FeedTimerPlan.Projection.localStart(after: event, in: events) else { return nil }
    await drain()
    return results.withLock { $0.removeValue(forKey: id) } ?? .notRequested
  }

  // Enqueue synchronously on the journal turn. ActivityKit suspension must
  // never let an earlier start land after a newer verified stop or erase.
  @discardableResult
  static func enqueue(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
    tail.withLock { previous in
      let next = Task { [previous] in
        await previous?.value
        await work()
      }
      previous = next
      return next
    }
  }

  static func drain() async {
    let last = tail.withLock { $0 }
    await last?.value
  }

  static func preferenceChanged(enabled: Bool, events: [CareEvent], practice: [CareEvent]) {
    enqueue {
      // Keep the Off turn even if a second tap has already turned the switch back on.
      pending.withLock { $0.removeAll() }
      for (shared, snapshot) in [(false, events), (true, practice)] {
        let projection = FeedTimerPlan.Projection(snapshot)
        TimerVisibilityCache.update(practice: shared) {
          $0.reconcile(projection, enabled: false)
        }
      }
      await dismissHidden(Timer.activities, enabled: enabled)
    }
  }

  static func checkArrivals() {
    enqueue { await dismissHidden(Timer.activities, enabled: true) }
  }

  static func observeArrivals() async {
    guard !Task.isCancelled else { return }
    let updates = Timer.activityUpdates
    // Include remote starts missed while the foreground subscription was cancelled.
    checkArrivals()
    for await timer in updates {
      guard !Task.isCancelled else { return }
      let activityID = timer.id
      let enabled = UserDefaults.standard.liveActivityEnabled
      enqueue {
        guard let current = Timer.activities.first(where: { $0.id == activityID }) else { return }
        await dismissHidden([current], enabled: enabled)
      }
    }
  }

  private static func dismissHidden(_ timers: [Timer], enabled: Bool) async {
    let allowed = enabled && UserDefaults.standard.liveActivityEnabled
    if !allowed { pending.withLock { $0.removeAll() } }
    for timer in timers {
      let attr = timer.attributes
      let practice = attr.sessionID.lowercased() != attr.byID.lowercased()
      let dismiss = TimerVisibilityCache.update(practice: practice) {
        $0.dismiss(attr.sessionID, enabled: allowed)
      }
      if dismiss {
        await timer.end(nil, dismissalPolicy: .immediate)
        try? FeedTimerKindCache.remove(for: attr.sessionID)
      }
    }
  }

  static func reconcile(
    _ events: [CareEvent], practiceAuthor: UUID? = nil, localStart: UUID? = nil,
    merged: Bool = false, realAuthor: UUID? = nil
  ) {
    let enabled = UserDefaults.standard.liveActivityEnabled
    enqueue {
      let projection = FeedTimerPlan.Projection(events, realAuthor: realAuthor)
      let allowed = enabled && UserDefaults.standard.liveActivityEnabled
      if !allowed { await dismissHidden(Timer.activities, enabled: false) }
      let skipped = TimerVisibilityCache.update(practice: practiceAuthor != nil) {
        $0.reconcile(projection, enabled: allowed)
        return $0.skipped
      }
      try? FeedTimerKindCache.removeClosed(projection.closed)
      guard allowed else { return }
      let timers = oldestObservedFirst()
      let plan = makePlan(
        projection, timers: timers, practiceAuthor: practiceAuthor, localStart: localStart,
        filter: (skipped, merged))
      let byID = Dictionary(uniqueKeysWithValues: timers.map { ($0.id, $0) })
      let removed = Set(plan.end)
      let retained = Set(
        timers.filter { !removed.contains($0.id) }.map { $0.attributes.sessionID.lowercased() })
      for id in plan.end {
        guard let timer = byID[id] else { continue }
        await timer.end(nil, dismissalPolicy: .immediate)
        if !retained.contains(timer.attributes.sessionID.lowercased()) {
          try? FeedTimerKindCache.remove(for: timer.attributes.sessionID)
        }
      }
      let changed = Set(
        projection.open.compactMap { !skipped.contains($0.id) && cache($0) ? $0.id : nil })
      for (id, session) in plan.keep {
        if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
        guard let timer = byID[id], let content = content(for: session) else { continue }
        let updated =
          timer.content.state != content.state || timer.content.staleDate != content.staleDate
        if changed.contains(session.id) || updated {
          await timer.update(content)
        }
      }
      if practiceAuthor != nil {
        results.withLock { reports in
          for id in plan.disabled { reports[id] = .disabled }
        }
      }
      for session in plan.start {
        let result = start(session, practiceAuthor: practiceAuthor)
        if practiceAuthor != nil { results.withLock { $0[session.id] = result } }
      }
    }
  }

  private static func start(_ session: Timeline.Session, practiceAuthor: UUID?) -> StartResult {
    guard UserDefaults.standard.liveActivityEnabled, let content = content(for: session) else {
      return .notRequested
    }
    let id = session.id.uuidString.lowercased()
    let attributes = FeedTimerAttributes(
      sessionID: id, byID: practiceAuthor?.uuidString.lowercased() ?? id)
    do {
      // Practice, or real sync once its flag is on (#612): a token the partner phone can push to.
      let shared = practiceAuthor != nil || SyncPolicy.realDataEnabled
      let created = try Timer.request(
        attributes: attributes, content: content, pushType: shared ? .token : nil)
      observed.withLock { $0.append(created.id) }
      if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
      return .started
    } catch {
      // A denied/background request cannot undo the save.
      return .failed(code(error))
    }
  }

  // Error codes only, never journal data: the trial page shows this text.
  private static func code(_ error: any Error) -> String {
    if let error = error as? ActivityAuthorizationError { return String(describing: error) }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  private static func makePlan(
    _ projection: FeedTimerPlan.Projection, timers: [Timer], practiceAuthor: UUID?,
    localStart: UUID?, filter: (skipped: Set<UUID>, merged: Bool)
  ) -> FeedTimerPlan {
    let existing = timers.map {
      FeedTimerPlan.Existing(
        activityID: $0.id, sessionID: $0.attributes.sessionID, byID: $0.attributes.byID,
        staleDate: $0.content.staleDate)
    }
    let requested = pending.withLock { waiting -> Set<UUID> in
      guard let practiceAuthor else { return Set([localStart].compactMap { $0 }) }
      if let localStart { waiting[practiceAuthor, default: []].insert(localStart) }
      waiting[practiceAuthor]?.subtract(projection.closed)
      waiting[practiceAuthor]?.subtract(filter.skipped)
      return waiting[practiceAuthor] ?? []
    }
    return FeedTimerPlan(
      projection: projection, existing: existing, practiceAuthor: practiceAuthor,
      localStarts: requested,
      replace: localStart.flatMap { projection.reopened.contains($0) ? $0 : nil },
      now: .now, skipped: filter.skipped,
      authorized: ActivityAuthorizationInfo().areActivitiesEnabled,
      sharedReal: practiceAuthor == nil && SyncPolicy.realDataEnabled, merged: filter.merged)
  }

  private static func oldestObservedFirst() -> [Timer] {
    let active = Timer.activities.filter {
      $0.activityState == .active || $0.activityState == .stale
    }
    let activeIDs = active.map(\.id)
    let liveIDs = Set(activeIDs)
    let orderedIDs = observed.withLock { order in
      order.removeAll { !liveIDs.contains($0) }
      let known = Set(order)
      order += activeIDs.filter { !known.contains($0) }
      return order
    }
    let timers = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
    return orderedIDs.compactMap { timers[$0] }
  }

  static func endUnmatched(in journal: Journal) async {
    await enqueue {
      let existing = oldestObservedFirst()
      guard !existing.isEmpty, let open = try? await journal.openTimerIDs() else { return }
      for timer in existing {
        let identifier = timer.attributes.sessionID
        if let id = UUID(uuidString: identifier), open.contains(id) { continue }
        await timer.end(nil, dismissalPolicy: .immediate)
        try? FeedTimerKindCache.remove(for: identifier)
      }
    }.value
  }

  static func clear(practice: Bool) async {
    await enqueue {
      TimerVisibilityCache.update(practice: practice) { $0.skipped.removeAll() }
      var retained: [String: FeedTimerKind] = [:]
      for timer in Timer.activities {
        let attr = timer.attributes
        guard (attr.sessionID.lowercased() != attr.byID.lowercased()) == practice else {
          retained[attr.sessionID] = FeedTimerKindCache.resolve(identifier: attr.sessionID)
          continue
        }
        await timer.end(nil, dismissalPolicy: .immediate)
        try? FeedTimerKindCache.remove(for: attr.sessionID)
      }
      if practice {
        pending.withLock { $0.removeAll() }
        results.withLock { $0.removeAll() }
        // Also remove hints written before remote starts arrived.
        try? FeedTimerKindCache.erase()
        for (id, kind) in retained { try? FeedTimerKindCache.store(kind, for: id) }
      }
    }.value
  }

  static func content(for session: Timeline.Session) -> ActivityContent<
    FeedTimerAttributes.ContentState
  >? {
    guard let millis = Int(exactly: (session.start.timeIntervalSince1970 * 1000).rounded()) else {
      return nil
    }
    return ActivityContent(
      state: .init(startedAtMs: millis, endedAtMs: nil),
      staleDate: session.start.addingTimeInterval(3 * 60 * 60),
      relevanceScore: session.kind == .nursing ? 100 : 50)
  }

  private static func cache(_ session: Timeline.Session) -> Bool {
    let id = session.id.uuidString.lowercased()
    let kind: FeedTimerKind = session.kind == .nursing ? .nursing : .pumping
    guard FeedTimerKindCache.resolve(identifier: id) != kind else { return false }
    do {
      try FeedTimerKindCache.store(kind, for: id)
      return true
    } catch { return false }
  }
}

private enum TimerVisibilityCache {
  // Keep session IDs out of UserDefaults and inside each journal's erase boundary.
  static func update<Result>(
    practice: Bool, _ edit: (inout FeedTimerPlan.Visibility) -> Result
  ) -> Result {
    let journal = practice ? "MembershipPracticeJournal" : "CareJournal"
    let file = PushDeviceFile<Set<UUID>>(
      directory: URL.applicationSupportDirectory.appending(path: "\(journal)/TimerVisibility"),
      project: "skipped")
    let previous = (try? file.read()) ?? []
    var visibility = FeedTimerPlan.Visibility(skipped: previous)
    let result = edit(&visibility)
    if visibility.skipped != previous {
      try? file.write(visibility.skipped.isEmpty ? nil : visibility.skipped)
    }
    return result
  }
}

extension FeedTimers.StartResult {
  // Practice trial copy (sync-design §15). Remove with the Practice journal page.
  var practiceNote: String {
    switch self {
    case .started: "Lock Screen timer started on this iPhone."
    case .disabled:
      "Live Activities are off for Changelog. "
        + "Turn them on in Settings > Changelog to see the Lock Screen timer."
    case .notRequested: "This iPhone didn’t request a Lock Screen timer."
    case .failed(let code): "The Lock Screen timer couldn’t start on this iPhone (\(code))."
    }
  }
}
