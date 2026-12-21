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
        for baseSize: CGFloat? in [nil, 19] {
          let host = UIHostingController(
            rootView: face.circularContent(heroBaseSize: baseSize)
              .fixedSize().dynamicTypeSize(typeSize))
          let size = host.sizeThatFits(in: circle)
          #expect(size.width > 0 && size.width <= circle.width)
          #expect(size.height > 0 && size.height <= circle.height)
        }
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
      for kind: CareAccessoryFace.Kind in [.feed, .diaper] {
        let face = CareAccessoryFace(kind: kind, content: fixture, now: now, family: family)
        let words = face.accessibilitySummary.lowercased().split { !$0.isLetter }.map(String.init)
        #expect(forbidden.isDisjoint(with: words))
      }
    }
  }

  @Test func pushAndReloadIncludeAllCareKinds() {
    let care = [CareWidgetFile.kind, CareWidgetFile.lastFeedKind, CareWidgetFile.lastDiaperKind]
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
