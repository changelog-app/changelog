import Core
import SwiftUI
import Testing
import UIKit
import WidgetKit

@MainActor
struct CareAccessoryFaceTests {
  private let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

  @Test(arguments: [DynamicTypeSize.large, .xxLarge])
  func longHeroFitsCircle(typeSize: DynamicTypeSize) {
    let date = now.addingTimeInterval(-1565 * 60)
    let value = DayLineWindow.hero(since: date, now: now, running: false)
    #expect(value == "26h 05m")
    let host = UIHostingController(
      rootView: CareAccessoryHero(value: value).fixedSize().dynamicTypeSize(typeSize))
    let size = host.sizeThatFits(in: CGSize(width: 200, height: 72))
    #expect(size.width > 0 && size.width <= 64)
  }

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
