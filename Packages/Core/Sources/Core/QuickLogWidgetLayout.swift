public struct QuickLogWidgetLayout: Sendable {
  public enum Tile: String, Hashable, Sendable {
    case bottle, wet, dirty, mixed, nursing, pump
  }

  public enum Slot: Equatable, Sendable {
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
    preferences: LogButtonPreferences, slots: [Slot] = [], small: Bool, nursing: Bool
  ) {
    let capacity = small ? 4 : 5
    let shown = preferences.shown.compactMap(Self.tile)
    // Only Growth shown: the widget is never blank.
    let settings = shown.isEmpty ? LogButtonPreferences().shown.compactMap(Self.tile) : shown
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

    if nursing, !tiles.contains(.nursing) {
      if tiles.count == capacity { tiles.removeLast() }
      tiles.append(.nursing)
    }
    let firstRow = tiles.count == 5 ? 3 : 2
    rows = [Array(tiles.prefix(firstRow)), Array(tiles.dropFirst(firstRow))].filter { !$0.isEmpty }
  }

  private static func tile(_ kind: LogButtonKind) -> Tile? {
    switch kind {
    case .bottle: .bottle
    case .diaper: .mixed
    case .nursing: .nursing
    case .pump: .pump
    case .growth: nil
    }
  }
}
