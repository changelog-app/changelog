#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import notify

  extension QAHooks {
    static func estimateFixtureOffsets(_ state: String) -> [Int] {
      switch state {
      case "band": [995, 825, 665, 515, 375, 255, 130, 0]
      case "learned": [750, 600, 450, 300, 150, 0]
      case "sparse": [1020, 680, 350, 15, 0]
      case "long": [2100, 1800, 1500, 1200, 900, 600, 300, 0]
      case "midnight": [30]
      case "empty": []
      default: [0]
      }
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
