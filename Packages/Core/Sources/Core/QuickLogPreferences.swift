public enum LogButtonKind: String, CaseIterable, Sendable {
  case bottle, diaper, nursing, pump
}

public struct LogButtonPreferences: Equatable, Sendable {
  public private(set) var order: [LogButtonKind]
  public private(set) var hidden: Set<LogButtonKind>

  public init(order: [LogButtonKind] = LogButtonKind.allCases, hidden: Set<LogButtonKind> = []) {
    var seen: Set<LogButtonKind> = []
    self.order = (order + LogButtonKind.allCases).filter { seen.insert($0).inserted }
    self.hidden = hidden.count == LogButtonKind.allCases.count ? [] : hidden
  }

  public init(stored: String) {
    let entries = stored.split(separator: ",").compactMap { entry -> (LogButtonKind, Bool)? in
      let hidden = entry.hasPrefix("-")
      let name = hidden ? entry.dropFirst() : entry
      return LogButtonKind(rawValue: String(name)).map { ($0, hidden) }
    }
    self.init(order: entries.map(\.0), hidden: Set(entries.filter(\.1).map(\.0)))
  }

  public var stored: String {
    order.map { (hidden.contains($0) ? "-" : "") + $0.rawValue }.joined(separator: ",")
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
    let visible = order.filter { !hidden.contains($0) || running.contains($0) }
    if visible.count <= 2 { return [visible] }
    return [order.prefix(2), order.suffix(2)].map { pair in
      pair.filter { visible.contains($0) }
    }
  }
}

public struct TimeShortcutPreferences: Equatable, Sendable {
  public static let options = [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120]
  public static let defaults = [5, 15, 30]

  public private(set) var minutes: [Int]
  public var ringEnabled: Bool

  public init(stored: String = "", ringEnabled: Bool = true) {
    let values = Set(stored.split(separator: ",").compactMap { Int($0) })
    minutes =
      values.count == 3 && values.isSubset(of: Self.options)
      ? values.sorted() : Self.defaults
    self.ringEnabled = ringEnabled
  }

  public var stored: String { minutes.map(String.init).joined(separator: ",") }

  public func ringMinutes(stopping: Bool) -> [Int] {
    stopping || ringEnabled ? minutes : []
  }

  public mutating func replace(at index: Int, with value: Int) {
    guard minutes.indices.contains(index), Self.options.contains(value), !minutes.contains(value)
    else { return }
    minutes[index] = value
    minutes.sort()
  }
}
