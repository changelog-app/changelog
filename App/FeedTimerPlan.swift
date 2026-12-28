import Core
import Foundation

extension UserDefaults {
  var liveActivityEnabled: Bool {
    object(forKey: "liveActivityEnabled") as? Bool ?? true
  }
}

struct FeedTimerPlan {
  struct Projection: Sendable {
    let realAuthor: UUID?
    let open: [Timeline.Session]
    let closed: Set<UUID>
    let reopened: Set<UUID>

    init(_ events: [CareEvent], realAuthor: UUID? = nil) {
      self.realAuthor = realAuthor
      open = Timeline(events: events, now: .now).openSessions.filter { $0.kind == .nursing }
      // Older versions also timed pumps. Their cards end here.
      let roots = events.compactMap { event -> UUID? in
        switch event.kind {
        case .nursingStart, .pumpStart: event.id
        default: nil
        }
      }
      closed = Set(roots).subtracting(open.map(\.id))
      var stops: [UUID: UUID] = [:]
      for event in events {
        switch event.kind {
        case .nursingStop(let id): stops[event.id] = id
        default: break
        }
      }
      reopened = Set(
        events.compactMap { event in
          if case .stopUndone(let id) = event.kind { return stops[id] }
          return nil
        }
      ).intersection(open.map(\.id))
    }

    static func localStart(after event: CareEvent, in events: [CareEvent]) -> UUID? {
      switch event.kind {
      case .nursingStart: return event.id
      case .stopUndone(let stop):
        switch events.first(where: { $0.id == stop })?.kind {
        case .nursingStop(let id): return id
        default: return nil
        }
      case .correction(let id, .some, _): return id
      default: return nil
      }
    }
  }

  struct Existing: Equatable {
    let activityID: String
    let sessionID: String
    let byID: String
    let staleDate: Date?

    // Local journals have no enrolled caregiver. Their session UUID doubles as
    // the local author marker, so a practice replay never touches a private timer.
    var isPrivate: Bool { sessionID.lowercased() == byID.lowercased() }
  }

  /// Sessions that were running while Live Activity was off. They stay hidden until they close.
  struct Visibility {
    var skipped: Set<UUID> = []

    /// `moved`: a merge can continue a running session under a new ID.
    mutating func reconcile(_ projection: Projection, enabled: Bool, moved: UUID? = nil) {
      if let moved, !skipped.isDisjoint(with: projection.closed) { skipped.insert(moved) }
      skipped.subtract(projection.closed)
      if !enabled { skipped.formUnion(projection.open.map(\.id)) }
    }

    mutating func dismiss(_ sessionID: String, enabled: Bool) -> Bool {
      guard let id = UUID(uuidString: sessionID) else { return !enabled }
      if !enabled { skipped.insert(id) }
      return skipped.contains(id)
    }
  }

  var end: [String] = []
  var keep: [(String, Timeline.Session)] = []
  var start: [Timeline.Session] = []

  init(
    projection: Projection, existing: [Existing], practiceAuthor: UUID?,
    localStarts: Set<UUID> = [], replace: UUID? = nil, now: Date, skipped: Set<UUID> = [],
    sharedReal: Bool = false, merged: Bool = false
  ) {
    let open = projection.open
    let sessions = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0) })
    var seen = Set<UUID>()
    // After undo the replacement subscribes to a new channel. Keeping the old
    // one would let a delayed end for the retired channel kill the resumed timer.
    let resumed = existing.reversed().filter {
      UUID(uuidString: $0.sessionID).map(projection.reopened.contains) == true
    }
    let resuming = Set(resumed.map(\.activityID))
    for timer in resumed + existing.filter({ !resuming.contains($0.activityID) })
    where timer.isPrivate == (practiceAuthor == nil) || sharedReal {
      guard let id = UUID(uuidString: timer.sessionID), !projection.closed.contains(id),
        id != replace, !skipped.contains(id),
        seen.insert(id).inserted
      else {
        end.append(timer.activityID)
        continue
      }
      if let session = sessions[id] {
        keep.append((timer.activityID, session))
      } else if let staleDate = timer.staleDate, staleDate <= now {
        end.append(timer.activityID)
      }
    }
    let restoreLocal = practiceAuthor == nil && !merged
    start = open.filter {
      let local = !sharedReal || $0.by == nil || $0.by == projection.realAuthor
      return !seen.contains($0.id) && !skipped.contains($0.id)
        && ((restoreLocal && local) || localStarts.contains($0.id))
        && now.timeIntervalSince($0.start) < 8 * 60 * 60
    }
  }
}
