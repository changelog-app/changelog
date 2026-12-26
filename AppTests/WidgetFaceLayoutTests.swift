import Core
import SwiftUI
import Testing
import WidgetKit

@MainActor
struct WidgetFaceLayoutTests {
  private let now = Date(timeIntervalSince1970: 1_765_729_800)
  private let textSizes: [DynamicTypeSize] = [.large, .xLarge, .xxLarge]

  private struct Fixture {
    let name: String
    let content: CareWidgetContent
    let minimum: Int

    init(_ name: String, _ content: CareWidgetContent, minimum: Int = 2) {
      (self.name, self.content, self.minimum) = (name, content, minimum)
    }
  }

  private struct Proposal {
    let screen: String
    let size: CGSize
    let margins: EdgeInsets
  }

  @Test(arguments: ["en_US", "en_GB"], [LegibilityWeight.regular, .bold])
  func careTimes(locale: String, weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: locale, weight: weight)
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular] {
      for proposal in try sizes(family) {
        for standby in family == .accessoryRectangular ? [false] : [false, true] {
          for fixture in states() {
            let face = CareWidgetFace(
              content: fixture.content, now: now, family: family, palette: .light, standby: standby,
              margins: proposal.margins)
            let context =
              "Care times \(family) \(proposal.screen) \(fixture.name), StandBy \(standby)"
            let hasPlot =
              (family == .systemMedium || family == .systemLarge)
              && !fixture.content.isDemoSession && !fixture.content.unavailable
            for typeSize in textSizes {
              let elements = careElements(
                fixture.content, family: family, standby: standby,
                roomy: typeSize == .large && proposal.size.height >= 132,
                hasRoomForTotals: proposal.size.height >= 300)
              try options.check(
                face, size: proposal.size, minimum: fixture.minimum, typeSize: typeSize,
                context: context, expectsPlotLabels: hasPlot, elements: elements)
            }
          }
        }
      }
    }
  }

  @Test(arguments: ["en_US", "en_GB"], [LegibilityWeight.regular, .bold])
  func quickLog(locale: String, weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: locale, weight: weight)
    let tiles: [QuickLogWidgetLayout.Tile] = [
      .bottle, .nursing, .pump, .wet, .dirty,
    ]
    for family: WidgetFamily in [.systemSmall, .systemMedium] {
      for proposal in try sizes(family) {
        for fixture in states() {
          for count in 1...(family == .systemSmall ? 4 : 5) {
            let selected = Array(tiles.prefix(count))
            let slots =
              selected.map(QuickLogWidgetLayout.Slot.action)
              + Array(repeating: .off, count: 5 - count)
            let face = QuickLogFace(
              content: fixture.content, now: now, family: family, palette: .light,
              preferences: LogButtonPreferences(), slots: slots)
            let context = "Quick log \(family) \(proposal.screen) \(fixture.name), \(count) keys"
            for typeSize in textSizes {
              try options.check(
                face, size: proposal.size, minimum: count, typeSize: typeSize, context: context,
                elements: quickLogElements(
                  fixture.content, small: family == .systemSmall, selected: selected))
            }
          }
        }
      }
    }
  }

  @Test func detectsMissingNamedTextWithSameLineCount() throws {
    let size = CGSize(width: 200, height: 70)
    let required: Set<String> = ["feed time", "estimate time"]
    for (role, missing) in [("estimate time", false), ("diaper time", true)] {
      let reading = try WidgetTextLayout.read(
        VStack {
          Text("14h 20m").widgetLayoutMark(.text, "feed time")
          Text("12:58 AM").widgetLayoutMark(.text, role)
        }, size: size)
      #expect(reading.violations(in: size, minimumTexts: 2).isEmpty)
      #expect(
        reading.missingElements(required) == (missing ? ["Missing element: estimate time"] : []))
    }
  }

  @Test func allowsRoundedAnchorsButRejectsRealOverflow() {
    let size = CGSize(width: 113.95, height: 113.95)
    for (edge, overflows) in [(114.0, false), (115.0, true)] {
      let bounds = CGRect(x: 0, y: 96, width: edge, height: edge - 96)
      let reading = WidgetTextLayout.Reading(
        lines: [], truncated: [], marks: [.init(kind: .region, bounds: bounds)],
        plot: [.init(text: -1, bounds: bounds)])
      #expect(reading.violations(in: size, minimumTexts: 0).isEmpty == !overflows)
    }
  }

}

extension WidgetFaceLayoutTests {
  private func careElements(
    _ content: CareWidgetContent, family: WidgetFamily, standby: Bool, roomy: Bool,
    hasRoomForTotals: Bool
  ) -> Set<String> {
    var expected: Set<String> = content.practice ? ["mode"] : []
    if content.isDemoSession { return expected }
    if content.unavailable { return expected.union(["unavailable"]) }
    expected.insert("day line")
    let snapshot = content.snapshot
    let nursing = snapshot?.runningFeedStart != nil
    let feed = nursing || snapshot?.lastFeedStart != nil
    let diaper = snapshot?.lastDiaper != nil
    if family != .accessoryRectangular && !feed && !diaper {
      return expected.union(["empty"])
    }
    expected.formUnion(["feed time", "diaper time", "feed glyph", "diaper glyph"])
    let large = family == .systemLarge
    if large { expected.insert("day-line title") }
    // The design may drop secondary rows under height pressure.
    if roomy && (large || family == .systemMedium) {
      if nursing {
        expected.formUnion(["start glyph", "start time"])
      } else if !standby && !content.practice && snapshot?.nextFeedAround != nil {
        expected.formUnion(["estimate glyph", "estimate time"])
      }
      if large && !standby && !content.practice {
        if nursing ? snapshot?.runningFeedSide != nil : snapshot?.lastFeed != nil {
          expected.insert("feed detail")
        }
        if snapshot?.lastDiaperKind != nil { expected.insert("diaper detail") }
        if hasRoomForTotals && snapshot?.today(on: now) != nil {
          for glyph in ["glyph-nurse", "glyph-bottle", "glyph-wet", "glyph-dirty"] {
            expected.formUnion([
              "\(glyph) total glyph", "\(glyph) total number", "\(glyph) total unit",
            ])
          }
        }
      }
    }
    return expected
  }

  private func quickLogElements(
    _ content: CareWidgetContent, small: Bool, selected: [QuickLogWidgetLayout.Tile]
  ) -> Set<String> {
    let snapshot = content.snapshot
    let nursing = snapshot?.runningFeedStart != nil
    let pumping = snapshot?.runningPumpStart != nil
    var expected: Set<String> = []
    if !small || content.quickLogOverride != nil {
      if content.practice { expected.insert("mode") }
      if content.unavailable { expected.insert("unavailable") }
    }
    if !small {
      if !content.practice { expected.insert("day line") }
      if nursing { expected.formUnion(["Nursing timer", "Nursing timer glyph"]) }
      if pumping { expected.formUnion(["Pumping timer", "Pumping timer glyph"]) }
      if !content.unavailable && !nursing && !pumping {
        if snapshot?.lastFeedStart != nil {
          expected.formUnion(["last feed label", "last feed time"])
        } else {
          expected.insert(snapshot?.lastDiaper == nil ? "empty" : "missing feed")
        }
      }
    }
    var keys = Set(selected)
    if nursing { keys.insert(.nursing) }
    if pumping { keys.insert(.pump) }
    for key in keys {
      let title =
        switch key {
        case .nursing where nursing: "Stop nursing"
        case .pump where pumping: "Stop pumping"
        default: key.rawValue.capitalized
        }
      expected.formUnion(["\(title) key glyph", "\(title) key label"])
      if small && ((key == .nursing && nursing) || (key == .pump && pumping)) {
        expected.insert("\(title) key timer")
      }
    }
    return expected
  }

  private func sizes(_ family: WidgetFamily) throws -> [Proposal] {
    let key: KeyPath<WidgetPhone, WidgetSizes.Face> =
      switch family {
      case .systemSmall: \.small
      case .systemLarge: \.large
      case .accessoryRectangular: \.rectangular
      default: \.medium
      }
    return try WidgetSizes.proposals(for: { $0[keyPath: key] }).map { phone in
      let face = phone[keyPath: key]
      let horizontal = (face.frame[0] - face.content[0]) / 2
      return Proposal(
        screen: phone.screen, size: CGSize(width: face.content[0], height: face.content[1]),
        margins: EdgeInsets(top: 0, leading: horizontal, bottom: 0, trailing: horizontal)
      )
    }
  }

  private func states() -> [Fixture] {
    let bottle = CareEvent(
      date: now - 125 * 60, kind: .bottle(amount: Volume(value: 480, unit: .milliliters)))
    let diaper = CareEvent(date: now - 45 * 60, kind: .diaper(.mixed))
    let pump = CareEvent(date: now - 860 * 60, kind: .pumpStart)
    let nursing = [Side.left, .right, .both].map { side in
      (side, CareEvent(date: now - 860 * 60, kind: .nursingStart(side: side)))
    }
    let old = CareEvent(date: now - 860 * 60, kind: .bottle(amount: nil))
    let future = CareEvent(date: now + (8 * 60 + 28) * 60, kind: .bottle(amount: nil))
    let recent = CareEvent(date: now - 15, kind: .bottle(amount: nil))
    let dense = (0..<12).map { CareEvent(date: now - Double(60 * $0), kind: .diaper(.mixed)) }
    return [
      Fixture("idle", content([bottle, diaper], interval: 180)),
      Fixture("no estimate", content([bottle, diaper])),
      Fixture("dense", content([bottle] + dense)),
      Fixture("fluid ounces", content([bottle] + dense, unit: .fluidOunces)),
      Fixture("pump", content([pump, bottle, diaper])),
      Fixture("both timers", content([nursing[0].1, pump, diaper])),
      Fixture("over twelve hours", content([old, diaper])),
      Fixture("12:58 AM", content([future, diaper])),
      Fixture("missing feed", content([diaper])),
      Fixture("missing diaper", content([bottle])),
      Fixture("just now", content([recent, diaper])),
      Fixture("practice", content([bottle, diaper], practice: true)),
      Fixture("practice empty", .emptyDemo, minimum: 1),
      Fixture("demo", .demoMode, minimum: 1),
      Fixture("empty", .empty, minimum: 1),
      Fixture("unavailable", .unavailable, minimum: 1),
      Fixture("practice unavailable", .practiceUnavailable, minimum: 1),
    ] + nursing.map { side, start in Fixture("nursing \(side)", content([start, diaper])) }
  }

  private func content(
    _ events: [CareEvent], interval: Int = 0, practice: Bool = false,
    unit: VolumeUnit = .milliliters
  ) -> CareWidgetContent {
    .ready(
      WidgetSnapshot(
        summary: Summary(events: events), generatedAt: now, intervalMinutes: interval,
        volumeUnit: unit, practice: practice))
  }
}

extension WidgetTextLayout.Reading {
  func missingElements(_ expected: Set<String>) -> [String] {
    let origins = lines.compactMap(\.origin)
    let present = Set(
      marks.compactMap { mark -> String? in
        guard !mark.bounds.isEmpty else { return nil }
        if mark.kind == .text && !mark.textOrigins.contains(where: origins.contains) {
          return nil
        }
        return mark.element
      })
    return expected.subtracting(present).sorted().map { "Missing element: \($0)" }
  }
}
