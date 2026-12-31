import Foundation

extension CareEvent.HLC: Comparable {
  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.wall, lhs.counter) < (rhs.wall, rhs.counter)
  }
}

/// Pure §3.2 clock. Remote stamps over 24 h ahead are quarantined: kept, never advance the clock.
public struct HybridClock: Equatable, Sendable {
  public typealias HLC = CareEvent.HLC

  public static let quarantineMs: Int64 = 24 * 60 * 60 * 1000
  /// The server's column is an `integer`.
  public static let maxCounter = Int64(Int32.max)

  public private(set) var last: HLC

  public init(last: HLC = HLC(wall: 0, counter: 0)) {
    self.last = last
  }

  public mutating func tick(nowMs: Int64) -> HLC {
    let wall = max(last.wall, nowMs)
    last = wall == last.wall ? Self.following(last) : HLC(wall: wall, counter: 0)
    return last
  }

  public mutating func receive(_ remote: HLC, nowMs: Int64) {
    guard !Self.isQuarantined(remote, nowMs: nowMs) else { return }
    let wall = max(last.wall, remote.wall, nowMs)
    let counters = [last, remote].filter { $0.wall == wall }.map(\.counter)
    last =
      counters.max().map { Self.following(HLC(wall: wall, counter: $0)) }
      ?? HLC(wall: wall, counter: 0)
  }

  /// A full counter goes on in the next millisecond. Only the end of time has none.
  private static func following(_ stamp: HLC) -> HLC {
    if stamp.counter < maxCounter { return HLC(wall: stamp.wall, counter: stamp.counter + 1) }
    guard stamp.wall < .max else { return HLC(wall: stamp.wall, counter: maxCounter) }
    return HLC(wall: stamp.wall + 1, counter: 0)
  }

  public static func isQuarantined(_ stamp: HLC, nowMs: Int64) -> Bool {
    let (edge, overflow) = nowMs.addingReportingOverflow(quarantineMs)
    return !overflow && stamp.wall > edge
  }

  /// §3.2 total order `(w, c, id)`; IDs compare as lowercase strings, as on the wire.
  public static func precedes(_ lhs: (HLC, UUID), _ rhs: (HLC, UUID)) -> Bool {
    lhs.0 != rhs.0
      ? lhs.0 < rhs.0 : lhs.1.uuidString.lowercased() < rhs.1.uuidString.lowercased()
  }
}
