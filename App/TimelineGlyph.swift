import Core
import SwiftUI

extension TimelineEntry {
  var shownValue: Entry {
    guard case .nursing(let start, let end, _) = value else { return value }
    return .nursing(start: start, end: end, side: shownNursingSide)
  }
}

extension Entry {
  var timelineGlyph: Image {
    switch self {
    case .bottle: Image("glyph-bottle")
    case .diaper: Image("glyph-diaper")
    case .note: Image(systemName: "note.text")
    case .growth: Image(systemName: "ruler")
    case .pump, .pumping: Image("glyph-pump")
    case .nursing(_, _, .right): Image("glyph-nurseR")
    case .nursing(_, _, .left): Image("glyph-nurse")
    case .nursing(_, _, .both): Image(systemName: "circle.fill")
    case .nursing(_, _, nil): Image(systemName: "circle")
    }
  }
}
