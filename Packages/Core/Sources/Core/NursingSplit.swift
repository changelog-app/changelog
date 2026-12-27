import Foundation

public struct NursingStretch: Equatable, Sendable {
  public let side: Side
  public let start: Date
  public let end: Date

  public var seconds: TimeInterval { end.timeIntervalSince(start) }

  fileprivate func bounded(start: Date? = nil, end: Date? = nil) -> Self {
    Self(side: side, start: start ?? self.start, end: end ?? self.end)
  }
}

public struct NursingSplit: Equatable, Sendable {
  static let minimumStretch: TimeInterval = 10
  public let stretches: [NursingStretch]

  public var leftSeconds: TimeInterval { seconds(on: .left) }
  public var rightSeconds: TimeInterval { seconds(on: .right) }
  public var totalSeconds: TimeInterval {
    guard let first = stretches.first, let last = stretches.last else { return 0 }
    return last.end.timeIntervalSince(first.start)
  }

  init?(_ stretches: [NursingStretch]) {
    guard stretches.contains(where: { $0.side == .left }),
      stretches.contains(where: { $0.side == .right }),
      !stretches.contains(where: { $0.side == .both })
    else { return nil }
    self.stretches = stretches
  }

  private func seconds(on side: Side) -> TimeInterval {
    stretches.filter { $0.side == side }.reduce(0) { $0 + $1.seconds }
  }

  public func acceptsStart(_ start: Date) -> Bool {
    stretches[0].end.timeIntervalSince(start) >= Self.minimumStretch
  }

  public func acceptsEnd(_ end: Date) -> Bool {
    end.timeIntervalSince(stretches[stretches.count - 1].start) >= Self.minimumStretch
  }

  public func adjusting(start: Date, end: Date) -> Self? {
    guard acceptsStart(start), acceptsEnd(end) else { return nil }
    return Self(Self.adjust(stretches, start: start, end: end))
  }

  static func replay(
    start: Date, end: Date, side: Side?, switches: [CareEvent]
  ) -> [NursingStretch] {
    var cursor = start
    var current = side
    var stretches: [NursingStretch] = []
    for event in switches where event.date <= end {
      guard case .nursingSwitch(_, let next) = event.kind, next != current else { continue }
      if let current {
        let boundary = max(cursor, event.date)
        stretches.append(NursingStretch(side: current, start: cursor, end: boundary))
        cursor = boundary
      }
      current = next
    }
    if let current {
      stretches.append(NursingStretch(side: current, start: cursor, end: end))
    }
    return fold(stretches)
  }

  /// Valid edits move only the outer ends. Clip older edits that crossed a switch.
  static func adjust(_ original: [NursingStretch], start: Date, end: Date) -> [NursingStretch] {
    guard !original.isEmpty else { return [] }
    var stretches = original
    stretches[0] = stretches[0].bounded(start: start)
    let last = stretches.count - 1
    stretches[last] = stretches[last].bounded(end: end)
    let clipped = stretches.map { $0.bounded(start: max(start, $0.start), end: min(end, $0.end)) }
      .filter { $0.seconds > 0 }
    if clipped.isEmpty {
      let side = original.last(where: { $0.start <= start })?.side ?? original[0].side
      return [NursingStretch(side: side, start: start, end: end)]
    }
    return fold(clipped)
  }

  private static func fold(_ stretches: [NursingStretch]) -> [NursingStretch] {
    var folded: [NursingStretch] = []
    var firstStart: Date?
    for stretch in stretches {
      let isShort = stretch.seconds < minimumStretch
      if let previous = folded.last, isShort || previous.side == stretch.side {
        folded[folded.count - 1] = previous.bounded(end: stretch.end)
      } else if !isShort {
        folded.append(stretch.bounded(start: firstStart))
        firstStart = nil
      } else if firstStart == nil {
        firstStart = stretch.start
      }
    }
    if folded.isEmpty, let first = stretches.first, let last = stretches.last {
      return [first.bounded(end: last.end)]
    }
    return folded
  }
}
