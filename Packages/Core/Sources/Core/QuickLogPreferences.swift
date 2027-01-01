import Foundation

public enum LogButtonKind: String, CaseIterable, Codable, Sendable {
  case bottle, diaper, nursing, pump, growth
}

public struct LogButtonPreferences: Equatable, Sendable {
  public private(set) var order: [LogButtonKind]
  public private(set) var hidden: Set<LogButtonKind>

  /// Growth is opt-in: an order that doesn't name it, like a record from before it existed, gets it last and hidden.
  public init(order: [LogButtonKind] = [], hidden: Set<LogButtonKind> = []) {
    var seen: Set<LogButtonKind> = []
    self.order = (order + LogButtonKind.allCases).filter { seen.insert($0).inserted }
    let hidden = order.contains(.growth) ? hidden : hidden.union([.growth])
    self.hidden = hidden.count == LogButtonKind.allCases.count ? [.growth] : hidden
  }

  private struct Record: Codable {
    let order: [LogButtonKind]
    let hidden: [LogButtonKind]
  }

  public init(stored: Data) {
    let record = try? JSONDecoder().decode(Record.self, from: stored)
    self.init(order: record?.order ?? [], hidden: Set(record?.hidden ?? []))
  }

  public func encoded() throws -> Data {
    try JSONEncoder().encode(Record(order: order, hidden: order.filter { hidden.contains($0) }))
  }

  public var shown: [LogButtonKind] { order.filter { !hidden.contains($0) } }

  public func canToggle(_ kind: LogButtonKind) -> Bool {
    hidden.contains(kind) || shown.count > 1
  }

  public mutating func toggle(_ kind: LogButtonKind) {
    guard canToggle(kind) else { return }
    if hidden.remove(kind) == nil { hidden.insert(kind) }
  }

  public mutating func move(_ kind: LogButtonKind, to index: Int) {
    guard let from = order.firstIndex(of: kind), order.indices.contains(index) else { return }
    order.remove(at: from)
    order.insert(kind, at: index)
  }

  public func rows(running: Set<LogButtonKind> = []) -> [[LogButtonKind]] {
    // A running session has its own controls: its button leaves.
    let leaving = running.subtracting(hidden)
    let visible = shown.filter { !leaving.contains($0) }
    if visible.isEmpty { return [] }
    if visible.count <= (leaving.isEmpty ? 2 : 3) { return [visible] }
    // A hidden button keeps its slot, so the others stay in their rows. Hidden Growth never had one.
    let slots = order.filter { !leaving.contains($0) && ($0 != .growth || visible.contains($0)) }
    return stride(from: 0, to: slots.count, by: 2)
      .map { slots[$0..<min($0 + 2, slots.count)].filter { visible.contains($0) } }
      .filter { !$0.isEmpty }
  }
}

public struct TimeShortcutPreferences: Equatable, Sendable {
  public static let options = [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120]
  public static let defaults = [5, 15, 30]
  public static let allowedMinutes = 1...120

  public private(set) var minutes: [Int]
  public var ringEnabled: Bool

  public init(stored: String = "", ringEnabled: Bool = true) {
    let fields = stored.split(separator: ",", omittingEmptySubsequences: false)
    let values = Set(fields.compactMap { Int($0) })
    minutes =
      fields.count == 3 && values.count == 3 && values.allSatisfy(Self.allowedMinutes.contains)
      ? values.sorted() : Self.defaults
    self.ringEnabled = ringEnabled
  }

  public var stored: String { minutes.map(String.init).joined(separator: ",") }

  public func ringMinutes(stopping: Bool) -> [Int] {
    stopping || ringEnabled ? minutes : []
  }

  public mutating func replace(at index: Int, with value: Int) {
    guard minutes.indices.contains(index), Self.allowedMinutes.contains(value),
      !minutes.contains(value)
    else { return }
    minutes[index] = value
    minutes.sort()
  }
}

public struct LogDrawerPreferenceLock: Sendable {
  private var locked: LogButtonPreferences?

  public init() {}

  public func resolve(_ stored: LogButtonPreferences) -> LogButtonPreferences {
    locked ?? stored
  }

  public mutating func track(_ running: Set<LogButtonKind>, stored: LogButtonPreferences) {
    locked = running.isEmpty ? nil : resolve(stored)
  }
}
