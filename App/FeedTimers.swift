import ActivityKit
import Core
import Foundation
import Synchronization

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

  static func reconcile(
    _ events: [CareEvent], practiceAuthor: UUID? = nil, localStart: UUID? = nil,
    merged: Bool = false, realAuthor: UUID? = nil
  ) {
    enqueue {
      let projection = FeedTimerPlan.Projection(events, realAuthor: realAuthor)
      let timers = oldestObservedFirst()
      let plan = makePlan(
        projection, timers, practiceAuthor, localStart, merged: merged)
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
      try? FeedTimerKindCache.removeClosed(projection.closed)
      let changed = Set(projection.open.compactMap { cache($0) ? $0.id : nil })
      for (id, session) in plan.keep {
        if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
        guard let timer = byID[id], let content = content(for: session) else { continue }
        let updated =
          timer.content.state != content.state || timer.content.staleDate != content.staleDate
        if changed.contains(session.id) || updated {
          await timer.update(content)
        }
      }
      let report: (UUID, StartResult) -> Void = { id, result in
        if practiceAuthor != nil { results.withLock { $0[id] = result } }
      }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else {
        for session in plan.start { report(session.id, .disabled) }
        return
      }
      for session in plan.start {
        guard let content = content(for: session) else { continue }
        let id = session.id.uuidString.lowercased()
        let attributes = FeedTimerAttributes(
          sessionID: id, byID: practiceAuthor?.uuidString.lowercased() ?? id)
        do {
          let created = try Timer.request(
            attributes: attributes, content: content, pushType: .token)
          observed.withLock { $0.append(created.id) }
          if let practiceAuthor { pending.withLock { _ = $0[practiceAuthor]?.remove(session.id) } }
          report(session.id, .started)
        } catch {
          // A denied/background request cannot undo the save.
          report(session.id, .failed(code(error)))
        }
      }
    }
  }

  // Error codes only, never journal data: the trial page shows this text.
  private static func code(_ error: any Error) -> String {
    if let error = error as? ActivityAuthorizationError { return String(describing: error) }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  private static func makePlan(
    _ projection: FeedTimerPlan.Projection, _ timers: [Timer], _ practiceAuthor: UUID?,
    _ localStart: UUID?, merged: Bool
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
      now: .now, sharedReal: practiceAuthor == nil && SyncPolicy.realDataEnabled, merged: merged)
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
