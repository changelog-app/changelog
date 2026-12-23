public struct QuickLogWidgetLayout: Sendable {
  public enum Tile: String, Hashable, Sendable {
    case bottle, wet, dirty, nursing, pump
  }

  public enum Slot: Sendable {
    case empty, off
    case action(Tile)

    public init?(rawValue: String) {
      switch rawValue {
      case "empty": self = .empty
      case "off": self = .off
      default:
        guard let tile = Tile(rawValue: rawValue) else { return nil }
        self = .action(tile)
      }
    }
  }

  public let rows: [[Tile]]

  public init(
    preferences: LogButtonPreferences, slots: [Slot] = [], small: Bool, nursing: Bool, pumping: Bool
  ) {
    let capacity = small ? 4 : 5
    let settings = preferences.shown.flatMap { kind -> [Tile] in
      switch kind {
      case .bottle: [.bottle]
      case .diaper: [.wet, .dirty]
      case .nursing: [.nursing]
      case .pump: [.pump]
      }
    }
    let configured = (slots + Array(repeating: .empty, count: capacity)).prefix(capacity)
    let explicit = configured.compactMap { slot -> Tile? in
      if case .action(let tile) = slot { return tile }
      return nil
    }
    var remaining = settings.filter { !explicit.contains($0) }.makeIterator()
    var seen: Set<Tile> = []
    var tiles = configured.compactMap { slot -> Tile? in
      switch slot {
      case .empty: remaining.next()
      case .off: nil
      case .action(let tile): seen.insert(tile).inserted ? tile : nil
      }
    }
    if tiles.isEmpty { tiles = Array(settings.prefix(capacity)) }

    let stops: [Tile] = (nursing ? [.nursing] : []) + (pumping ? [.pump] : [])
    let missing = stops.filter { !tiles.contains($0) }
    let overflow = max(0, tiles.count + missing.count - capacity)
    let replace = tiles.indices.reversed().filter { !stops.contains(tiles[$0]) }.prefix(overflow)
    for (index, stop) in zip(replace.reversed(), missing) {
      tiles[index] = stop
    }
    tiles.append(contentsOf: missing.dropFirst(overflow))
    let firstRow = tiles.count == 5 ? 3 : 2
    rows = [Array(tiles.prefix(firstRow)), Array(tiles.dropFirst(firstRow))].filter { !$0.isEmpty }
  }
}
