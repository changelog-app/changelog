import Foundation

// What reports say about an entry: its kind and what was done with it. Never one of its values.

extension Entry {
  public var word: ReportWord {
    switch self {
    case .bottle: .bottle
    case .diaper: .diaper
    case .nursing: .nursing
    case .growth: .growth
    case .note: .note
    case .pumping, .pump: .pump
    }
  }
}

extension CareEvent {
  public var words: [ReportField: ReportWord] {
    let (kind, change): (ReportWord?, ReportWord) =
      switch self.kind {
      case .bottle: (.bottle, .added)
      case .diaper: (.diaper, .added)
      case .growth: (.growth, .added)
      case .note: (.note, .added)
      case .pump: (.pump, .added)
      case .nursingStart: (.nursing, .started)
      case .nursingSwitch: (.nursing, .switched)
      case .nursingStop: (.nursing, .stopped)
      case .stopUndone: (.nursing, .resumed)
      case .pumpStart: (.pump, .started)
      case .pumpStop: (.pump, .stopped)
      case .pumpAmount: (.pump, .edited)
      case .correction(_, let entry?, _): (entry.word, .edited)
      case .correction: (nil, .removed)
      }
    return [ReportField.kind: kind, .change: change].compactMapValues(\.self)
  }
}
