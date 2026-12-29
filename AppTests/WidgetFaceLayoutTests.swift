import Core
import SwiftUI
import Testing
import WidgetKit

@MainActor
struct WidgetFaceLayoutTests {
  let now = Date(timeIntervalSince1970: 1_765_729_800)
  private let textSizes: [DynamicTypeSize] = [.large, .xLarge, .xxLarge]

  @Test func finishedNursingDetailNamesBothSides() {
    #expect(CareWidgetFace.finishedNursingDetail(.both) == "Nursing, both sides")
    #expect(CareWidgetFace.finishedNursingDetail(.left) == "Nursing, left")
    #expect(CareWidgetFace.finishedNursingDetail(.right) == "Nursing, right")
    #expect(CareWidgetFace.finishedNursingDetail(nil) == "Nursing")
  }

  private struct Fixture {
    let name: String
    let content: CareWidgetContent
    let minimum: Int

    init(_ name: String, _ content: CareWidgetContent, minimum: Int = 2) {
      (self.name, self.content, self.minimum) = (name, content, minimum)
    }
  }

  struct Room {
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
          // StandBy also hides sides, amounts and the estimate.
          let same =
            standby ? [
                "no estimate", "around now", "around now since yesterday", "fluid ounces",
                "nursing right", "nursing both",
              ] : []
          for fixture in states() where !same.contains(fixture.name) {
            let face = CareWidgetFace(
              content: fixture.content, now: now, family: family,
              palette: standby || family == .accessoryRectangular ? .light : .clayLight,
              standby: standby, margins: proposal.margins)
            let context =
              "Care times \(family) \(proposal.screen) \(fixture.name), StandBy \(standby)"
            let hasPlot =
              (family == .systemMedium || family == .systemLarge)
              && !fixture.content.isDemoSession && !fixture.content.unavailable
            for typeSize in textSizes {
              var elements = careElements(
                fixture.content, family: family, standby: standby,
                room: Room(height: proposal.size.height, typeSize: typeSize, bold: weight == .bold))
              let clustered = ["dense", "fluid ounces"].contains(fixture.name) && !standby
              if clustered && family != .accessoryRectangular {
                elements.insert("cluster count")
              }
              try options.check(
                face, size: proposal.size, minimum: fixture.minimum, typeSize: typeSize,
                context: context, expectsPlotLabels: hasPlot, elements: elements,
                known: knownIssue(fixture.name, family: family, on: proposal, standby, options))
            }
          }
        }
      }
    }
  }

  private static let standard: [QuickLogWidgetLayout.Tile] = [.bottle, .mixed, .nursing, .pump]

  /// Quick log shows no clock time and no side, so one locale and one of each kind of state cover it.
  @Test(arguments: [LegibilityWeight.regular, .bold])
  func quickLog(weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: "en_US", weight: weight)
    let names = [
      "idle", "nursing left", "practice", "practice empty", "demo",
      "empty", "unavailable", "practice unavailable",
    ]
    let plain = states().filter { names.contains($0.name) }
    #expect(plain.count == names.count)
    let taps = QuickLogConfirmation(bottle: 2, wet: 12, dirty: 1, mixed: 2, expiry: now + 60)
    let fixtures =
      plain.map { ($0, nil) }
      + plain.filter { ["idle", "nursing left"].contains($0.name) }.map {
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
          let counts = ["idle", "nursing left"].contains(fixture.name) ? Array(1...most) : [most]
          for selected in counts.map({ Array(tiles.prefix($0)) }) + [Self.standard] {
            let count = selected.count
            let slots =
              selected.map(QuickLogWidgetLayout.Slot.action)
              + Array(repeating: .off, count: 5 - count)
            let face = QuickLogFace(
              content: fixture.content, now: now, family: family, palette: .clayLight,
              preferences: LogButtonPreferences(), slots: slots, confirmation: confirmation)
            let context = "Quick log \(family) \(proposal.screen) \(fixture.name), \(count) keys"
            for typeSize in textSizes {
              try options.check(
                face, size: proposal.size, minimum: count, typeSize: typeSize, context: context,
                elements: quickLogElements(
                  fixture.content, selected: selected, logged: confirmation != nil),
                // Listed on #671: https://github.com/changelog-app/changelog/issues/671#issuecomment-8110685566
                known: confirmation != nil && family == .systemSmall && count == 4
                  && selected.contains(.wet)
                  && ["320", "375x667"].contains(proposal.screen)
                  ? "Logged 12 glyph-wet key label truncated" : nil)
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

  @Test(arguments: [LegibilityWeight.regular, .bold])
  func nextFeedStaysAtNinePoints(weight: LegibilityWeight) throws {
    let feed = CareEvent(date: now - (104 * 60 + 20) * 60, kind: .bottle(amount: nil))
    let face = NextFeedAccessoryFace(content: content([feed], interval: 105 * 60), now: now)
    for phone in try sizes(.accessoryRectangular) {
      let reading = try WidgetTextLayout.read(
        face.environment(\.legibilityWeight, weight), size: phone.size)
      #expect(reading.lines.count >= 5 && reading.truncated.isEmpty)
      #expect(reading.lines.allSatisfy { $0.points >= 9 }, "\(phone.screen), \(weight)")
    }
  }

  /// Listed on #671: https://github.com/changelog-app/changelog/issues/671#issuecomment-8109770123
  private func knownIssue(
    _ state: String, family: WidgetFamily, on phone: Proposal, _ standby: Bool,
    _ options: WidgetTextLayout.Configuration
  ) -> String? {
    switch (family, state) {
    case (.systemLarge, "fluid ounces") where phone.screen == "320" && !standby:
      "feed detail truncated"
    case (.accessoryRectangular, "12:58 AM")
    where options.locale == "en_US"
      && (phone.screen == "320" || phone.screen == "375x667" && options.weight == .bold):
      "feed time below 9 pt"
    default: nil
    }
  }

  @Test func detectsEveryMissingGraphicOnTheDayLine() throws {
    for family: WidgetFamily in [.systemMedium, .accessoryRectangular] {
      let proposal = try #require(sizes(family).first)
      for (state, count) in [
        ("nursing since 45 min", 9), ("idle", 8), ("around now", 7),
      ] {
        let fixture = try #require(states().first { $0.name == state })
        let snapshot = try #require(fixture.content.snapshot)
        let reading = try WidgetTextLayout.read(
          CareWidgetFace(
            content: fixture.content, now: now, family: family, palette: .light,
            margins: proposal.margins), size: proposal.size)
        let drawn = lineElements(snapshot, standby: false)
        #expect(drawn.count == count)
        #expect(reading.missingElements(drawn).isEmpty)
        for name in drawn {
          var cut = reading
          cut.marks.removeAll { $0.element == name }
          #expect(cut.missingElements(drawn) == ["Missing element: \(name)"])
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
      Fixture("around now", content([bottle, diaper], interval: 120)),
      Fixture("around now since yesterday", content([old, diaper], interval: 120)),
      Fixture("dense", content([bottle] + dense)),
      Fixture("fluid ounces", content([bottle] + dense, unit: .fluidOunces)),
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
