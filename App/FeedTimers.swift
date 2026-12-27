import ActivityKit
import Core
import Foundation
import Synchronization

struct FeedTimerSystem: Sendable {
  typealias Content = ActivityContent<FeedTimerAttributes.ContentState>

  struct Card {
    let id: String
    let attributes: FeedTimerAttributes
    let content: Content
    let dismiss: () async -> Void
    let update: (Content) async -> Void
  }

  var visibility = TimerVisibilityFile()
  var kindDirectoryOverride: URL?
  var kindDirectory: URL? { kindDirectoryOverride ?? FeedTimerKindCache.directory }
  var enabled: @Sendable () -> Bool = { UserDefaults.standard.liveActivityEnabled }
  var authorized: @Sendable () -> Bool = { ActivityAuthorizationInfo().areActivitiesEnabled }
  var eraseBlocked: @Sendable () -> Bool = { PhoneErase.blocked }
  var active: @Sendable () -> [Card] = {
    FeedTimers.Timer.activities.compactMap { timer in
      guard timer.activityState == .active || timer.activityState == .stale else { return nil }
      return Card(
        id: timer.id, attributes: timer.attributes, content: timer.content,
        dismiss: { await timer.end(nil, dismissalPolicy: .immediate) },
        update: { await timer.update($0) })
    }
  }
  var request: @Sendable (FeedTimerAttributes, Content) throws -> String = { attributes, content in
    try FeedTimers.Timer.request(attributes: attributes, content: content, pushType: nil).id
  }
}

enum FeedTimers {
  typealias Timer = Activity<FeedTimerAttributes>
  @TaskLocal static var system = FeedTimerSystem()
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
      system.visibility.update { $0.reconcile(projection, enabled: false) }
      await dismissHidden(enabled: enabled)
    }
  }

  private static func dismissHidden(enabled: Bool) async {
    let allowed = enabled && system.enabled()
    if !allowed { pending.withLock { $0.removeAll() } }
    for timer in oldestObservedFirst() {
      let id = timer.attributes.sessionID
      // The list belongs to the real journal. A practice card has nothing to remember there.
      let real = id.lowercased() == timer.attributes.byID.lowercased()
      let dismiss = real ? system.visibility.update { $0.dismiss(id, enabled: allowed) } : !allowed
      guard dismiss else { continue }
      await timer.dismiss()
      try? FeedTimerKindCache.remove(for: id, in: system.kindDirectory)
    }
  }

  static func reconcile(
    _ events: [CareEvent], practiceAuthor: UUID? = nil, localStart: UUID? = nil,
    merged: Bool = false, realAuthor: UUID? = nil
  ) {
    let enabled = system.enabled()
    enqueue {
      let projection = FeedTimerPlan.Projection(events, realAuthor: realAuthor)
      guard !system.eraseBlocked() else {
        return await endUnmatched(open: Set(projection.open.map(\.id)))
      }
      let allowed = enabled && system.enabled()
      if !allowed { await dismissHidden(enabled: false) }
      let skipped: Set<UUID> =
        practiceAuthor != nil
        ? []
        : system.visibility.update {
          $0.reconcile(projection, enabled: allowed, moved: merged ? localStart : nil)
          return $0.skipped
        }
      try? FeedTimerKindCache.removeClosed(projection.closed, in: system.kindDirectory)
      guard allowed else { return }
      let timers = oldestObservedFirst()
      let plan = makePlan(
        projection, timers, practiceAuthor, localStart, filter: (skipped, merged))
      let byID = Dictionary(uniqueKeysWithValues: timers.map { ($0.id, $0) })
      await end(Set(plan.end), of: timers)
      guard !system.eraseBlocked() else { return }
      let changed = Set(
        projection.open.compactMap { !skipped.contains($0.id) && cache($0) ? $0.id : nil })
      for (id, session) in plan.keep {
        guard !system.eraseBlocked() else { return }
        if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
        guard let timer = byID[id], let content = content(for: session) else { continue }
        let updated =
          timer.content.state != content.state || timer.content.staleDate != content.staleDate
        if changed.contains(session.id) || updated {
          await timer.update(content)
        }
      }
      guard system.authorized() else { return }
      for session in plan.start {
        guard !system.eraseBlocked(), system.enabled(), let content = content(for: session)
        else { continue }
        let id = session.id.uuidString.lowercased()
        let attributes = FeedTimerAttributes(
          sessionID: id, byID: practiceAuthor?.uuidString.lowercased() ?? id)
        do {
          let created = try system.request(attributes, content)
          observed.withLock { $0.append(created) }
          if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
        } catch {
          // A denied/background request cannot undo the save.
        }
      }
    }
  }

  private static func end(_ removed: Set<String>, of timers: [FeedTimerSystem.Card]) async {
    let retained = Set(
      timers.filter { !removed.contains($0.id) }.map { $0.attributes.sessionID.lowercased() })
    for timer in timers where removed.contains(timer.id) {
      await timer.dismiss()
      if !retained.contains(timer.attributes.sessionID.lowercased()) {
        try? FeedTimerKindCache.remove(for: timer.attributes.sessionID, in: system.kindDirectory)
      }
    }
  }

  private static func makePlan(
    _ projection: FeedTimerPlan.Projection, _ timers: [FeedTimerSystem.Card],
    _ practiceAuthor: UUID?, _ localStart: UUID?, filter: (skipped: Set<UUID>, merged: Bool)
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

  private static func oldestObservedFirst() -> [FeedTimerSystem.Card] {
    let active = system.active()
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
      await endUnmatched(open: open, among: existing)
    }.value
  }

  private static func endUnmatched(
    open: Set<UUID>, among existing: [FeedTimerSystem.Card]? = nil
  ) async {
    for timer in existing ?? oldestObservedFirst() {
      let identifier = timer.attributes.sessionID
      if let id = UUID(uuidString: identifier), open.contains(id) { continue }
      await timer.dismiss()
      try? FeedTimerKindCache.remove(for: identifier, in: system.kindDirectory)
    }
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
      state: .init(
        startedAtMs: millis, endedAtMs: nil, side: session.kind == .nursing ? session.side : nil),
      staleDate: session.start.addingTimeInterval(3 * 60 * 60),
      relevanceScore: session.kind == .nursing ? 100 : 50)
  }

  private static func cache(_ session: Timeline.Session) -> Bool {
    let id = session.id.uuidString.lowercased()
    let kind: FeedTimerKind = session.kind == .nursing ? .nursing : .pumping
    guard FeedTimerKindCache.resolve(identifier: id, in: system.kindDirectory) != kind else {
      return false
    }
    do {
      try FeedTimerKindCache.store(kind, for: id, in: system.kindDirectory)
      return true
    } catch { return false }
  }
}

extension FeedTimers {
  /// Shows "Switched", then the usual label. Both writes take the side from the saved session: a card read late can
  /// still hold the old one. A newer switch or Stop wins.
  static func confirmSwitch(
    _ id: UUID, in journal: Journal, hold: @MainActor () async -> Void
  ) async {
    guard let saved = await openSession(id, in: journal), let normal = content(for: saved),
      let staleDate = normal.staleDate, staleDate > .now, !Task.isCancelled
    else { return }
    let confirmation = FeedTimerSystem.Content(
      state: normal.state, staleDate: .distantPast, relevanceScore: normal.relevanceScore)
    await write(confirmation, for: id, in: journal)
    // Never hold the reconciliation queue while the label is visible. Stop
    // must still be able to end this activity before the delay expires.
    await hold()
    await write(normal, for: id, in: journal)
  }

  private static func write(
    _ content: FeedTimerSystem.Content, for id: UUID, in journal: Journal
  ) async {
    await enqueue {
      guard system.enabled(), let session = await openSession(id, in: journal),
        Self.content(for: session)?.state == content.state,
        let timer = oldestObservedFirst().first(where: {
          // `system.active` already leaves out ended and dismissed cards.
          UUID(uuidString: $0.attributes.sessionID) == id && $0.content.state.endedAtMs == nil
        })
      else { return }
      await timer.update(content)
    }.value
  }

  private static func openSession(_ id: UUID, in journal: Journal) async -> Timeline.Session? {
    try? await journal.openTimers().first { $0.id == id }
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
