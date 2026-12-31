import Core
import SwiftUI

extension Entry {
  func dayLineGlyph(diaperKind: Bool) -> Image {
    guard diaperKind, case .diaper(_, let kind) = self else { return timelineGlyph }
    return switch kind {
    case .wet: Image("glyph-wet")
    case .dirty: Image("glyph-dirty")
    case .mixed: Image("glyph-mixed")
    }
  }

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
