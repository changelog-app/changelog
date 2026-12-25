import Foundation

public enum NewerEntries: Equatable, Sendable {
  case none
  case count(Int)
  /// Unsupported history exists, but the schema cannot prove an exact entry count.
  case some
}

extension Journal {
  public func loadWithNewerEntries(recovering event: CareEvent? = nil) throws -> (
    events: [CareEvent], newerEntries: NewerEntries
  ) {
    let history = try loadReplay(recovering: event)
    return (history.events, history.newerEntries)
  }
}

/// Read only the identity fields of a line already classified as unsupported.
private enum NewerTarget: Decodable {
  case entry(UUID)
  case pump(UUID)
  case amount(stop: UUID)
  case correction(entry: UUID, observed: [UUID])

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: EventKey.self)
    guard try fields.decode(Int.self, forKey: .version) == 2 else {
      throw CareEvent.Unsupported()
    }
    let id = try fields.decode(UUID.self, forKey: .id)
    switch try fields.decode(String.self, forKey: .type) {
    case "bottle", "diaper", "growth", "nursingStart": self = .entry(id)
    case "pump": self = .pump(id)
    case "nursingSwitch": self = try .entry(fields.decode(UUID.self, forKey: .start))
    case "pumpAmount": self = try .amount(stop: fields.decode(UUID.self, forKey: .stop))
    case "correction":
      self = try .correction(
        entry: fields.decode(UUID.self, forKey: .entry),
        observed: fields.decode([UUID].self, forKey: .observed))
    default: throw CareEvent.Unsupported()
    }
  }
}

extension Journal.Replay {
  var newerEntries: NewerEntries {
    guard skipped > 0 else { return .none }
    var entries = Set<UUID>()
    var possibleUndos: [UUID: Set<UUID>] = [:]
    var amounts = Set<UUID>()
    var pumps: [UUID: Set<UUID>] = [:]
    let decoder = JSONDecoder()
    for line in lines where line.events == nil {
      guard let target = try? decoder.decode(NewerTarget.self, from: line.bytes) else {
        return .some
      }
      switch target {
      case .entry(let id): entries.insert(id)
      case .pump(let id):
        entries.insert(id)
        pumps[id, default: []].insert(id)
      case .amount(let stop): amounts.insert(stop)
      case .correction(let id, let observed):
        entries.insert(id)
        possibleUndos[id, default: []].formUnion(observed)
      }
    }

    var deletes: [UUID: Set<UUID>] = [:]
    for event in events {
      switch event.kind {
      case .pumpStop(let start): pumps[event.id, default: []].insert(start)
      case .pump, .pumpStart: pumps[event.id, default: []].insert(event.id)
      case .correction(let id, nil, _): deletes[id, default: []].insert(event.id)
      default: break
      }
    }
    for stop in amounts {
      guard let owners = pumps[stop], owners.count == 1, let id = owners.first else {
        return .some
      }
      entries.insert(id)
    }

    lazy var histories = Timeline.index(events).histories
    for (id, removed) in deletes where entries.contains(id) {
      let uncertain = removed.intersection(possibleUndos[id] ?? [])
      if removed == uncertain { continue }
      if var history = histories[id] {
        // A readable Undo may already have restored an earlier deletion.
        history.corrections.removeAll { uncertain.contains($0.id) }
        if !Timeline.project(history, nowMs: nil).hidden { continue }
      }
      entries.remove(id)
    }
    return entries.isEmpty ? .none : .count(entries.count)
  }
}
