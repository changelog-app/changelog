public struct QuickLogWidgetLayout: Sendable {
  public enum Tile: Hashable, Sendable {
    case bottle, wet, dirty, nursing, pump
  }

  private static let smallOrder: [Tile] = [.nursing, .bottle, .wet, .dirty, .pump]
  public let rows: [[Tile]]

  /// #626 privacy placeholder: the arrangement can't depend on running state, yet any timer may be
  /// running and needs its Stop. Both timer keys, placed as if both ran; drawn idle by the face.
  public static func redacted(preferences: LogButtonPreferences, small: Bool) -> Self {
    Self(preferences: preferences, small: small, nursing: true, pumping: true)
  }

  public init(preferences: LogButtonPreferences, small: Bool, nursing: Bool, pumping: Bool) {
    let order =
      small && preferences.order == LogButtonKind.allCases
      ? [.nursing, .bottle, .diaper, .pump] : preferences.order
    let visible: [Tile] = order.flatMap { kind -> [Tile] in
      let shown = !preferences.hidden.contains(kind)
      return switch kind {
      case .bottle: shown ? [.bottle] : []
      case .diaper: shown ? [.wet, .dirty] : []
      case .nursing: nursing || shown ? [.nursing] : []
      case .pump: pumping || shown ? [.pump] : []
      }
    }
    if small {
      let stops: [Tile] = (nursing ? [.nursing] : []) + (pumping ? [.pump] : [])
      let candidates = Self.smallOrder.filter { visible.contains($0) && !stops.contains($0) }
      let selected = Set((stops + candidates).prefix(4))
      let tiles = visible.filter { selected.contains($0) }
      rows = [Array(tiles.prefix(2)), Array(tiles.dropFirst(2))].filter { !$0.isEmpty }
    } else {
      let instant = visible.filter { $0 != .nursing && $0 != .pump }
      let sessions = visible.filter { $0 == .nursing || $0 == .pump }
      rows = [instant, sessions].filter { !$0.isEmpty }
    }
  }
}
