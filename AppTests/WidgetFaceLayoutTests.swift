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
              try options.check(
                face, size: proposal.size, minimum: fixture.minimum, typeSize: typeSize,
                context: context, expectsPlotLabels: hasPlot)
            }
          }
        }
      }
    }
  }

  @Test(arguments: ["en_US", "en_GB"], [LegibilityWeight.regular, .bold])
  func quickLog(locale: String, weight: LegibilityWeight) throws {
    let options = WidgetTextLayout.Configuration(locale: locale, weight: weight)
    let tiles: [QuickLogWidgetLayout.Slot] = [
      .action(.bottle), .action(.nursing), .action(.pump), .action(.wet), .action(.dirty),
    ]
    for family: WidgetFamily in [.systemSmall, .systemMedium] {
      for proposal in try sizes(family) {
        for fixture in states() {
          for count in 1...(family == .systemSmall ? 4 : 5) {
            let slots = Array(tiles.prefix(count)) + Array(repeating: .off, count: 5 - count)
            let face = QuickLogFace(
              content: fixture.content, now: now, family: family, palette: .light,
              preferences: LogButtonPreferences(), slots: slots)
            let context = "Quick log \(family) \(proposal.screen) \(fixture.name), \(count) keys"
            for typeSize in textSizes {
              try options.check(
                face, size: proposal.size, minimum: count, typeSize: typeSize, context: context)
            }
          }
        }
      }
    }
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
