import ActivityKit
import Core
import Foundation
import Synchronization

enum FeedTimers {
  typealias Timer = Activity<FeedTimerAttributes>
  private static let tail = Mutex<Task<Void, Never>?>(nil)
  private static let observed = Mutex<[String]>([])
  private static let pending = Mutex<[UUID: Set<UUID>]>([:])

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

  static func preferenceChanged(enabled: Bool, events: [CareEvent]) {
    enqueue {
      // Keep the Off turn even if a second tap has already turned the switch back on.
      let projection = FeedTimerPlan.Projection(events)
      TimerVisibilityFile().update { $0.reconcile(projection, enabled: false) }
      await dismissHidden(enabled: enabled)
    }
  }

  private static func dismissHidden(enabled: Bool) async {
    let allowed = enabled && UserDefaults.standard.liveActivityEnabled
    if !allowed { pending.withLock { $0.removeAll() } }
    for timer in oldestObservedFirst() {
      let id = timer.attributes.sessionID
      guard TimerVisibilityFile().update({ $0.dismiss(id, enabled: allowed) }) else { continue }
      await timer.end(nil, dismissalPolicy: .immediate)
      try? FeedTimerKindCache.remove(for: id)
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
      if !allowed { await dismissHidden(enabled: false) }
      let skipped = TimerVisibilityFile().update {
        $0.reconcile(projection, enabled: allowed, moved: merged ? localStart : nil)
        return $0.skipped
      }
      try? FeedTimerKindCache.removeClosed(projection.closed)
      guard allowed else { return }
      let timers = oldestObservedFirst()
      let plan = makePlan(
        projection, timers, practiceAuthor, localStart, filter: (skipped, merged))
      let byID = Dictionary(uniqueKeysWithValues: timers.map { ($0.id, $0) })
      await end(Set(plan.end), of: timers)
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
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      for session in plan.start {
        guard UserDefaults.standard.liveActivityEnabled, let content = content(for: session)
        else { continue }
        let id = session.id.uuidString.lowercased()
        let attributes = FeedTimerAttributes(
          sessionID: id, byID: practiceAuthor?.uuidString.lowercased() ?? id)
        do {
          let created = try Timer.request(
            attributes: attributes, content: content, pushType: nil)
          observed.withLock { $0.append(created.id) }
          if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
        } catch {
          // A denied/background request cannot undo the save.
        }
      }
    }
  }

  private static func end(_ removed: Set<String>, of timers: [Timer]) async {
    let retained = Set(
      timers.filter { !removed.contains($0.id) }.map { $0.attributes.sessionID.lowercased() })
    for timer in timers where removed.contains(timer.id) {
      await timer.end(nil, dismissalPolicy: .immediate)
      if !retained.contains(timer.attributes.sessionID.lowercased()) {
        try? FeedTimerKindCache.remove(for: timer.attributes.sessionID)
      }
    }
  }

  private static func makePlan(
    _ projection: FeedTimerPlan.Projection, _ timers: [Timer], _ practiceAuthor: UUID?,
    _ localStart: UUID?, filter: (skipped: Set<UUID>, merged: Bool)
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
      return waiting[practiceAuthor] ?? []
    }
    return FeedTimerPlan(
      projection: projection, existing: existing, practiceAuthor: practiceAuthor,
      localStarts: requested,
      replace: localStart.flatMap { projection.reopened.contains($0) ? $0 : nil },
      now: .now, skipped: filter.skipped,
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
      if !practice { TimerVisibilityFile().update { $0.skipped.removeAll() } }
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

struct TimerVisibilityFile {
  // Session IDs stay inside the journal's folder, so erasing the journal erases them.
  var journal = URL.applicationSupportDirectory.appending(path: "CareJournal")

  @discardableResult
  func update<Result>(_ edit: (inout FeedTimerPlan.Visibility) -> Result) -> Result {
    let file = PushDeviceFile<Set<UUID>>(
      directory: journal.appending(path: "TimerVisibility"), project: "skipped",
      createParents: false)
    let previous = (try? file.read()) ?? []
    var visibility = FeedTimerPlan.Visibility(skipped: previous)
    let result = edit(&visibility)
    if visibility.skipped != previous {
      // Fails once the journal is erased: its folder never comes back.
      try? file.write(visibility.skipped.isEmpty ? nil : visibility.skipped)
    }
    return result
  }
}
