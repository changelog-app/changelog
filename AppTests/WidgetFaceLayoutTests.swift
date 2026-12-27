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

  private struct Room {
    let height: CGFloat
    let typeSize: DynamicTypeSize
    let bold: Bool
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
          // Care times ignores pumps, and StandBy also hides sides, amounts and the estimate.
          let same =
            ["pump"]
            + (standby ? ["no estimate", "fluid ounces", "nursing right", "nursing both"] : [])
          for fixture in states() where !same.contains(fixture.name) {
            let face = CareWidgetFace(
              content: fixture.content, now: now, family: family, palette: .light, standby: standby,
              margins: proposal.margins)
            let context =
              "Care times \(family) \(proposal.screen) \(fixture.name), StandBy \(standby)"
            let hasPlot =
              (family == .systemMedium || family == .systemLarge)
              && !fixture.content.isDemoSession && !fixture.content.unavailable
            for typeSize in textSizes {
              var elements = careElements(
                fixture.content, family: family, standby: standby,
                room: Room(height: proposal.size.height, typeSize: typeSize, bold: weight == .bold))
              if fixture.name == "dense", !standby, family != .accessoryRectangular {
                elements.insert("cluster count")
              }
              try options.check(
                face, size: proposal.size, minimum: fixture.minimum, typeSize: typeSize,
                context: context, expectsPlotLabels: hasPlot, elements: elements)
            }
          }
        }
      }
    }
  }

  /// Quick log shows no clock time and no side, so one locale and one of each kind of state cover it.
  @Test(arguments: [LegibilityWeight.regular, .bold])
  func quickLog(weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: "en_US", weight: weight)
    let names = [
      "idle", "pump", "both timers", "nursing left", "practice", "practice empty", "demo",
      "empty", "unavailable", "practice unavailable",
    ]
    let plain = states().filter { names.contains($0.name) }
    #expect(plain.count == names.count)
    let taps = QuickLogConfirmation(bottle: 1, wet: 2, dirty: 2, expiry: now + 60)
    let fixtures =
      plain.map { ($0, nil) }
      + plain.filter { ["idle", "both timers"].contains($0.name) }.map {
        (Fixture("\($0.name), logged", $0.content), taps)
      }
    let tiles: [QuickLogWidgetLayout.Tile] = [
      .bottle, .nursing, .pump, .wet, .dirty,
    ]
    for family: WidgetFamily in [.systemSmall, .systemMedium] {
      for proposal in try sizes(family) {
        for (fixture, confirmation) in fixtures {
          // One to five keys with and without timers. The other states change only labels, so the full face is enough.
          let most = family == .systemSmall ? 4 : 5
          let counts = ["idle", "both timers"].contains(fixture.name) ? Array(1...most) : [most]
          for count in counts {
            let selected = Array(tiles.prefix(count))
            let slots =
              selected.map(QuickLogWidgetLayout.Slot.action)
              + Array(repeating: .off, count: 5 - count)
            let face = QuickLogFace(
              content: fixture.content, now: now, family: family, palette: .light,
              preferences: LogButtonPreferences(), slots: slots, confirmation: confirmation)
            let context = "Quick log \(family) \(proposal.screen) \(fixture.name), \(count) keys"
            for typeSize in textSizes {
              try options.check(
                face, size: proposal.size, minimum: count, typeSize: typeSize, context: context,
                elements: quickLogElements(
                  fixture.content, selected: selected, logged: confirmation != nil))
            }
          }
        }
      }
    }
  }

  /// The row height once kept larger text from growing on every phone.
  @Test func nextFeedGrowsWithTextOnEveryPhone() throws {
    let bottle = CareEvent(date: now - 12 * 60, kind: .bottle(amount: nil))
    let face = NextFeedAccessoryFace(content: content([bottle], interval: 165), now: now)
    let phones = WidgetSizes.phones.filter { $0.source == "measured" }
    #expect(phones.count > 2)
    for phone in phones {
      let size = phone.rectangular.content
      let heights = try [DynamicTypeSize.large, .xLarge, .xxLarge].map { typeSize in
        let reading = try WidgetTextLayout.read(
          face.dynamicTypeSize(typeSize), size: CGSize(width: size[0], height: size[1]))
        return try #require(reading.lines.map(\.bounds.height).max())
      }
      #expect(heights[0] < heights[1] && heights[1] < heights[2], "\(phone.screen): \(heights)")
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

  @Test func rejectsDayLineCollisionsWithTextAndCapsules() {
    let size = CGSize(width: 100, height: 50)
    let chip = WidgetTextLayout.Mark(
      kind: .plotObstacle, bounds: CGRect(x: 20, y: 10, width: 12, height: 12),
      element: "chip")
    let axis = WidgetTextLayout.Mark(
      kind: .plotObstacle, bounds: CGRect(x: 10, y: 20, width: 52, height: 2),
      element: "axis")
    for (left, collides) in [(62.0, true), (64.0, false)] {
      let origin = CGPoint(x: left, y: 17)
      let reading = WidgetTextLayout.Reading(
        lines: [
          .init(text: 0, bounds: CGRect(x: left, y: 20, width: 10, height: 8), origin: origin)
        ],
        truncated: [],
        marks: [
          chip, axis,
          .init(
            kind: .container, bounds: CGRect(x: left, y: 19, width: 20, height: 12),
            textOrigins: [origin],
            element: "Practice"),
        ])
      let violations = reading.violations(in: size, minimumTexts: 1)
      #expect(violations.count == (collides ? 2 : 0))
      #expect(violations.contains { $0.contains("touches day-line axis") } == collides)
      #expect(violations.contains { $0.contains("axis") && $0.contains("Practice") } == collides)
    }
  }

  @Test func scalesToAtLeastNinePoints() {
    for (points, preferred, expected) in [
      (12.0, 0.55, 9.0), (19.0, 0.45, 9.0), (23.0, 0.5, 11.5), (36.0, 0.0, 9.0),
    ] {
      let scale = Pebble.Widget.minimumTextScale(preferred, points: points)
      #expect(abs(scale * points - expected) < 0.001)
    }
  }

}

extension WidgetFaceLayoutTests {
  private func careElements(
    _ content: CareWidgetContent, family: WidgetFamily, standby: Bool, room: Room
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

  private func quickLogElements(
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
        case .bottle where logged: "Logged"
        case .wet where logged, .dirty where logged: "Logged 2"
        default: key.rawValue.capitalized
        }
      let glyph =
        switch key {
        case .nursing: "glyph-nurse"
        case .bottle, .wet, .dirty, .pump: "glyph-\(key.rawValue)"
        }
      expected.formUnion(["\(title) \(glyph) key glyph", "\(title) \(glyph) key label"])
      if (key == .nursing && nursing) || (key == .pump && pumping) {
        expected.insert("\(title) \(glyph) key timer")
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
      (side.rawValue, CareEvent(date: now - 860 * 60, kind: .nursingStart(side: side)))
    }
    let old = CareEvent(date: now - 860 * 60, kind: .bottle(amount: nil))
    let future = CareEvent(date: now + (8 * 60 + 28) * 60, kind: .bottle(amount: nil))
    let recent = CareEvent(date: now - 15, kind: .bottle(amount: nil))
    let dense = (0..<12).map { CareEvent(date: now - Double(60 * $0), kind: .diaper(.mixed)) }
    let started = CareEvent(date: now - 45 * 60, kind: .nursingStart(side: .left))
    return [
      Fixture("nursing since 45 min", content([started, bottle, diaper])),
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
    let tagged = marks.filter { $0.kind == .text }.flatMap(\.textOrigins)
    let untagged = lines.filter { line in !tagged.contains { $0 == line.origin } }
    return expected.subtracting(present).sorted().map { "Missing element: \($0)" }
      + untagged.map { "Untagged text at \($0.bounds)" }
  }
}
