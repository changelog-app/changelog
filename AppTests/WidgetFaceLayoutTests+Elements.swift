import Core
import SwiftUI
import WidgetKit

/// What each face must show for a log. A missing one fails, even when everything else is there.
extension WidgetFaceLayoutTests {
  func careElements(
    _ content: CareWidgetContent, family: WidgetFamily, standby: Bool, room: Room
  ) -> Set<String> {
    var expected: Set<String> = content.practice ? ["mode"] : []
    if content.isDemoSession { return expected }
    if content.unavailable { return expected.union(["unavailable"]) }
    expected.formUnion(["day line", "axis"])
    let snapshot = content.snapshot
    let nursing = snapshot?.runningFeedStart != nil
    let feed = nursing || snapshot?.lastFeedStart != nil
    let diaper = snapshot?.lastDiaper != nil
    if family != .accessoryRectangular && !feed && !diaper {
      return expected.union(["empty"])
    }
    expected.formUnion(["feed time", "diaper time", "feed glyph", "diaper glyph", "now"])
    if let snapshot, family != .accessoryRectangular || !content.practice {
      expected.formUnion(lineElements(snapshot, standby: standby))
    }
    let large = family == .systemLarge
    if large { expected.insert("day-line title") }
    guard large || family == .systemMedium else { return expected }
    // Without room, rows drop from the lowest priority up (widgets §5). Each limit is what the measured sizes hold.
    let tall = room.height >= 132
    let estimate = !nursing && !standby && !content.practice && snapshot?.nextFeedAround != nil
    let foot = nursing || estimate
    if large || tall {
      if nursing { expected.formUnion(["start glyph", "start time"]) }
      if estimate { expected.formUnion(["estimate glyph", "estimate time"]) }
    }
    guard !standby && !content.practice else { return expected }
    let regular = room.typeSize == .large
    let details = foot ? tall && regular && !room.bold : tall || (regular && room.height >= 113)
    if large || details {
      if nursing ? snapshot?.runningFeedSide != nil : snapshot?.lastFeed != nil {
        expected.insert("feed detail")
      }
      if snapshot?.lastDiaperKind != nil { expected.insert("diaper detail") }
    }
    let totals = room.height >= 300 || (!foot && (room.height >= 285 || room.typeSize < .xxLarge))
    if large && totals && snapshot?.totals(now: now) != nil {
      for glyph in ["glyph-nurse", "glyph-bottle", "glyph-wet", "glyph-dirty"] {
        expected.formUnion([
          "\(glyph) total glyph", "\(glyph) total number", "\(glyph) total unit",
        ])
      }
    }
    return expected
  }

  /// What the day line draws for this log.
  func lineElements(_ snapshot: WidgetSnapshot, standby: Bool) -> Set<String> {
    let lanes = DayLineWindow.lanes(snapshot.visibleMarks(now: now))
    var expected: Set<String> = ["axis", "now"]
    if !lanes.feeds.isEmpty { expected.formUnion(["feed entry", "feed stem"]) }
    if !lanes.diapers.isEmpty { expected.formUnion(["diaper entry", "diaper stem"]) }
    if let start = snapshot.runningFeedStart {
      expected.insert("session")
      if start >= DayLineWindow(now: now).start {
        expected.formUnion(["session entry", "session stem"])
      }
    } else if !standby && snapshot.visibleEstimate(now: now) != nil {
      expected.formUnion(["estimate", "estimate stem"])
    }
    return expected
  }

  func quickLogElements(
    _ content: CareWidgetContent, selected: [QuickLogWidgetLayout.Tile], logged: Bool
  ) -> Set<String> {
    let snapshot = content.snapshot
    let nursing = snapshot?.runningFeedStart != nil
    let pumping = snapshot?.runningPumpStart != nil
    var expected: Set<String> = []
    if content.quickLogOverride != nil {
      if content.practice { expected.insert("mode") }
      if content.unavailable { expected.insert("unavailable") }
    }
    var keys = Set(selected)
    if nursing { keys.insert(.nursing) }
    if pumping { keys.insert(.pump) }
    for key in keys {
      let title =
        switch key {
        case .nursing where nursing: "Stop nursing"
        case .pump where pumping: "Stop pumping"
        case .bottle where logged, .mixed where logged: "Logged 2"
        case .wet where logged: "Logged 12"
        case .dirty where logged: "Logged"
        default: key.rawValue.capitalized
        }
      let glyph =
        switch key {
        case .nursing: "glyph-nurse"
        case .bottle, .wet, .dirty, .mixed, .pump: "glyph-\(key.rawValue)"
        }
      expected.formUnion(["\(title) \(glyph) key glyph", "\(title) \(glyph) key label"])
      if (key == .nursing && nursing) || (key == .pump && pumping) {
        expected.insert("\(title) \(glyph) key timer")
      }
    }
    return expected
  }
}

extension WidgetTextLayout.Reading {
  func missingElements(_ expected: Set<String>) -> [String] {
    let origins = lines.compactMap(\.origin)
    let present = Set(
      marks.compactMap { mark -> String? in
        guard !mark.bounds.isEmpty else { return nil }
        if mark.kind == .text {
          // A suffix with its own tag doesn't stand in for the time beside it.
          let suffix =
            mark.element == "suffix"
            ? [] : marks.filter { $0.element == "suffix" }.flatMap(\.textOrigins)
          guard mark.textOrigins.contains(where: { origins.contains($0) && !suffix.contains($0) })
          else { return nil }
        }
        return mark.element
      })
    let tagged = marks.filter { $0.kind == .text }.flatMap(\.textOrigins)
    let untagged = lines.filter { line in !tagged.contains { $0 == line.origin } }
    return expected.subtracting(present).sorted().map { "Missing element: \($0)" }
      + untagged.map { "Untagged text at \($0.bounds)" }
  }
}
