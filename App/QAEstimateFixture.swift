#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import SwiftUI
  import notify

  @Observable final class QAPresentationState {
    var typeSize = DynamicTypeSize.large
  }

  struct QAEstimateEnvironment: ViewModifier {
    @Environment(QAPresentationState.self) private var state
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
      // A presented sheet can retain its inherited override after Today updates.
      content
        .dynamicTypeSize(QAHooks.testDynamicType ? state.typeSize : typeSize)
    }
  }

  extension QAHooks {
    static func estimateFixtureOffsets(_ state: String) -> [Int] {
      switch state {
      case "band": [995, 825, 665, 515, 375, 255, 130, 0]
      case "merged": [995, 825, 665, 515, 375, 255, 130, 20, 0]
      case "learned": [750, 600, 450, 300, 150, 0]
      case "sparse": [521, 376, 221, 0]
      case "long": [2100, 1800, 1500, 1200, 900, 600, 300, 0]
      case "threeDays": [4320, 3700, 3080, 2460, 1840, 1220, 600, 0]
      case "midnight": [60]
      case "empty": []
      default: [0]
      }
    }

    static func estimateFixtureEvents(_ state: String, now: Date) -> [CareEvent] {
      guard state == "aroundNow" else {
        return estimateFixtureOffsets(state).map {
          CareEvent(date: now - Double($0 * 60), kind: .bottle(amount: nil))
        }
      }
      // Fixed times, so that a later clock shows each state of the same log.
      let night = DateComponents(year: 2026, month: 1, day: 5, hour: 3, minute: 20)
      guard let feed = Calendar.current.date(from: night) else { return [] }
      let milk = Volume(value: 120, unit: .milliliters)
      return [
        CareEvent(date: feed - 40 * 60, kind: .bottle(amount: milk)),
        CareEvent(date: feed - 10 * 60, kind: .diaper(.wet)),
        CareEvent(date: feed, kind: .bottle(amount: milk)),
      ]
    }

    static func startNursingOnEstimateRequest(_ store: QuickLogStore) async {
      guard enabled, UserDefaults.standard.bool(forKey: "qaEstimateNursing") else { return }
      let requests = AsyncStream<Void> { continuation in
        var token: Int32 = 0
        notify_register_dispatch("com.kivarsha.changelog.qa-estimate-nursing", &token, .main) { _ in
          continuation.yield(())
        }
        let registered = token
        continuation.onTermination = { _ in notify_cancel(registered) }
      }
      for await _ in requests {
        guard !Task.isCancelled else { return }
        _ = await store.save(.nursingStart(side: .left), at: date(.now))
        return
      }
    }
  }
#endif
