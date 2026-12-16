import Foundation

public enum ImportKind: String, CaseIterable, Sendable {
  case bottle, nursing, pump, diaper, weight, note
}

/// One Timeline entry, even when the journal represents it with a start and a stop.
struct ImportedEntry: Sendable {
  let kind: ImportKind
  let events: [CareEvent]

  var date: Date {
    let root = events[0]
    if case .pump(_, let duration?) = root.kind {
      return root.date.addingTimeInterval(-duration)
    }
    return root.date
  }
}

public struct HuckleberryFile: Sendable {
  let entries: [ImportedEntry]
  let duplicateRows: Int
  let runningFeeds: Int
  let diaperSizes: Int
  let diaperColors: Int
  let diaperConsistencies: Int
}

public struct HuckleberryPreview: Sendable {
  let pending: [ImportedEntry]
  public let counts: [ImportKind: Int]
  public var count: Int { pending.count }
  public let dateRange: ClosedRange<Date>?
  public let alreadyImported: Int
  public let duplicateRows: Int
  public let runningFeeds: Int
  public let diaperSizes: Int
  public let diaperColors: Int
  public let diaperConsistencies: Int

  init(file: HuckleberryFile, pending: [ImportedEntry], alreadyImported: Int) {
    self.pending = pending
    self.alreadyImported = alreadyImported
    self.duplicateRows = file.duplicateRows
    self.runningFeeds = file.runningFeeds
    self.diaperSizes = file.diaperSizes
    self.diaperColors = file.diaperColors
    self.diaperConsistencies = file.diaperConsistencies
    self.counts = pending.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    let first = pending.lazy.map(\.date).min()
    let last = pending.lazy.compactMap { $0.events.last?.date }.max()
    if let start = first, let end = last {
      dateRange = start...end
    } else {
      dateRange = nil
    }
  }
}
