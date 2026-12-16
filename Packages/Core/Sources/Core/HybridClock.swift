import Foundation

/// Hybrid logical clock stamp `[wallMs, counter]` (sync-design §3.2).
public struct HLC: Comparable, Hashable, Sendable {
  public let wall: Int64
  public let counter: Int64

  public init(wall: Int64, counter: Int64) {
    self.wall = wall
    self.counter = counter
  }

  public static func < (lhs: HLC, rhs: HLC) -> Bool {
    (lhs.wall, lhs.counter) < (rhs.wall, rhs.counter)
  }
}

/// Pure §3.2 clock. Remote stamps over 24 h ahead are quarantined: kept, never advance the clock.
public struct HybridClock: Equatable, Sendable {
  public static let quarantineMs: Int64 = 24 * 60 * 60 * 1000

  public private(set) var last: HLC

  public init(last: HLC = HLC(wall: 0, counter: 0)) {
    self.last = last
  }

  public mutating func tick(nowMs: Int64) -> HLC {
    let wall = max(last.wall, nowMs)
    last = HLC(wall: wall, counter: wall == last.wall ? last.counter + 1 : 0)
    return last
  }

  public mutating func receive(_ remote: HLC, nowMs: Int64) {
    guard !Self.isQuarantined(remote, nowMs: nowMs) else { return }
    let wall = max(last.wall, remote.wall, nowMs)
    let counter: Int64
    switch (last.wall == wall, remote.wall == wall) {
    case (true, true): counter = max(last.counter, remote.counter) + 1
    case (true, false): counter = last.counter + 1
    case (false, true): counter = remote.counter + 1
    case (false, false): counter = 0
    }
    last = HLC(wall: wall, counter: counter)
  }

  public static func isQuarantined(_ stamp: HLC, nowMs: Int64) -> Bool {
    stamp.wall > nowMs + quarantineMs
  }

  /// §3.2 total order `(w, c, id)`; IDs compare as lowercase strings, as on the wire.
  public static func precedes(_ lhs: (HLC, UUID), _ rhs: (HLC, UUID)) -> Bool {
    lhs.0 != rhs.0
      ? lhs.0 < rhs.0 : lhs.1.uuidString.lowercased() < rhs.1.uuidString.lowercased()
  }
}
