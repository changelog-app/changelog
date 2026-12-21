import Core
import SwiftUI
import Testing
import UIKit
import WidgetKit

@MainActor
struct CareAccessoryFaceTests {
  private let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

  #if DEBUG
    @Test(arguments: [DynamicTypeSize.large, .xxLarge])
    func longHeroFitsCircle(typeSize: DynamicTypeSize) {
      let content = CareWidgetContent.ready(SyntheticWidget.long.snapshot(now: now))
      let circle = CGSize(width: 72, height: 72)
      for kind: CareAccessoryFace.Kind in [.feed, .diaper] {
        let face = CareAccessoryFace(
          kind: kind, content: content, now: now, family: .accessoryCircular)
        #expect(face.heroValue == "26h 05m")
        #expect(face.heroBaseSize == 17)
        let host = UIHostingController(
          rootView: face.circularContent().fixedSize().dynamicTypeSize(typeSize))
        let size = host.sizeThatFits(in: circle)
        #expect(size.width > 0 && size.width <= circle.width, "\(kind): \(size)")
        #expect(size.height > 0 && size.height <= circle.height, "\(kind): \(size)")
      }
    }

    @Test func longAccessibilityUsesSpelledDuration() {
      let long = CareWidgetContent.ready(SyntheticWidget.long.snapshot(now: now))
      #expect(summary(.feed, long) == "Last feed, 26 hours 5 minutes ago.")
      #expect(summary(.diaper, long) == "Last diaper, 26 hours 5 minutes ago.")
    }
  #endif

  @Test func timesOnlyAccessibility() {
    let events = [
      CareEvent(date: now - 7500, kind: .bottle(amount: Volume(value: 120, unit: .milliliters))),
      CareEvent(date: now - 2700, kind: .diaper(.mixed)),
    ]
    let idle = content(events)
    #expect(summary(.feed, idle) == "Last feed, 2 hours 5 minutes ago.")
    #expect(summary(.diaper, idle) == "Last diaper, 45 minutes ago.")
    let running = content(events + [CareEvent(date: now - 720, kind: .nursingStart(side: .left))])
    #expect(summary(.feed, running) == "Feed in progress, 12 minutes.")
    #expect(summary(.diaper, running) == summary(.diaper, idle))
    #expect(summary(.feed, .empty) == "Last feed, Not logged.")
    #expect(summary(.diaper, .emptyDemo) == "Practice. Last diaper, Not logged.")
    #expect(summary(.diaper, .practiceUnavailable) == "Practice. Last diaper, Unavailable.")
  }

  @Test(arguments: [WidgetFamily.accessoryCircular, .accessoryInline])
  func accessibilityOmitsCareDetails(family: WidgetFamily) {
    let events = [
      CareEvent(date: now - 7500, kind: .bottle(amount: Volume(value: 120, unit: .milliliters))),
      CareEvent(date: now - 2700, kind: .diaper(.mixed)),
    ]
    let idle = content(events)
    let running = content(events + [CareEvent(date: now - 720, kind: .nursingStart(side: .right))])
    #expect(idle.snapshot?.lastFeed?.kind == .bottle)
    #expect(idle.snapshot?.lastFeed?.amount == 120)
    #expect(idle.snapshot?.lastDiaperKind == .mixed)
    #expect(running.snapshot?.runningFeedSide == .right)

    let forbidden: Set<String> = ["left", "right", "bottle", "wet", "dirty", "mixed", "ml", "oz"]
    for fixture in [idle, running] {
      for kind: CareAccessoryFace.Kind in [.feed, .diaper, .estimate] {
        let face = CareAccessoryFace(kind: kind, content: fixture, now: now, family: family)
        let words = face.accessibilitySummary.lowercased().split { !$0.isLetter }.map(String.init)
        #expect(forbidden.isDisjoint(with: words))
      }
    }
  }

  @Test(arguments: [WidgetFamily.accessoryCircular, .accessoryInline])
  func nextFeedEstimateStates(family: WidgetFamily) throws {
    let feed = CareEvent(date: now - 125 * 60, kind: .bottle(amount: nil))
    let recentFeed = CareEvent(date: now - 60, kind: .bottle(amount: nil))
    let running = CareEvent(date: now - 720, kind: .nursingStart(side: .left))
    func snapshot(_ events: [CareEvent], practice: Bool = false) -> CareWidgetContent {
      .ready(
        WidgetSnapshot(
          summary: Summary(events: events), generatedAt: now, intervalMinutes: 180,
          practice: practice))
    }
    func face(_ content: CareWidgetContent) -> CareAccessoryFace {
      CareAccessoryFace(kind: .estimate, content: content, now: now, family: family)
    }

    let around = face(snapshot([feed]))
    let date = try #require(around.estimate)
    #expect(date == now + 55 * 60)
    let time = date.formatted(.dateTime.hour().minute())
    #expect(around.accessibilitySummary == "Next feed estimate: around \(time).")
    let distant = face(snapshot([recentFeed]))
    #expect(distant.estimate == now + 179 * 60)
    #expect(distant.accessibilitySummary.hasPrefix("Next feed estimate: around "))
    let nursing = face(snapshot([running]))
    #expect(nursing.heroValue == "12m")
    #expect(nursing.accessibilitySummary == "Feed in progress, 12 minutes.")
    let practice = face(snapshot([running], practice: true))
    #expect(practice.estimate == nil && practice.heroValue == nil)
    #expect(practice.accessibilitySummary == "Practice.")
    for none in [.empty, content([feed])] {
      #expect(face(none).estimate == nil)
      #expect(face(none).accessibilitySummary == "No next feed estimate.")
    }
    #expect(face(.unavailable).accessibilitySummary == "Next feed estimate, Unavailable.")
  }

  @Test func pushAndReloadIncludeAllCareKinds() {
    let care = [
      CareWidgetFile.kind, CareWidgetFile.lastFeedKind, CareWidgetFile.lastDiaperKind,
      CareWidgetFile.nextFeedKind,
    ]
    let quickLog = CareWidgetFile.quickLogKind
    let token = Data([1, 2, 3])
    for kind in care {
      #expect(CarePushHandler.token(token, placedKinds: [kind]) == token)
    }
    #expect(CarePushHandler.token(token, placedKinds: care + [quickLog]) == token)
    #expect(CarePushHandler.token(token, placedKinds: [quickLog]) == nil)
    #expect(CarePushHandler.token(token, placedKinds: []) == nil)
    var kinds: [String] = []
    SnapshotPublisher.reloadWidgets { kinds.append($0) }
    #expect(kinds.sorted() == (care + [quickLog]).sorted())
  }

  private func content(_ events: [CareEvent]) -> CareWidgetContent {
    .ready(WidgetSnapshot(summary: Summary(events: events), generatedAt: now))
  }

  private func summary(_ kind: CareAccessoryFace.Kind, _ content: CareWidgetContent) -> String {
    CareAccessoryFace(kind: kind, content: content, now: now, family: .accessoryCircular)
      .accessibilitySummary
  }
}
