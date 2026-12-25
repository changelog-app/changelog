#if DEBUG && targetEnvironment(simulator)
  import Core
  import Foundation
  import SwiftUI
  import notify

  @Observable final class QAPresentationState {
    var typeSize = DynamicTypeSize.large
    var estimateInactive = false
  }

  struct QAEstimateEnvironment: ViewModifier {
    @Environment(QAPresentationState.self) private var state
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
      // A presented sheet can retain its inherited override after Today updates.
      content
        .dynamicTypeSize(QAHooks.testDynamicType ? state.typeSize : typeSize)
        .environment(\.scenePhase, state.estimateInactive ? .inactive : scenePhase)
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
      case "midnight": [60]
      case "empty": []
      default: [0]
      }
    }

    static func estimatePrivacyRequests() -> AsyncStream<Bool> {
      AsyncStream { continuation in
        guard enabled, UserDefaults.standard.bool(forKey: "qaEstimatePrivacy") else {
          continuation.finish()
          return
        }
        let tokens = [("inactive", true), ("active", false)].map { state, inactive in
          var token: Int32 = 0
          notify_register_dispatch(
            "com.kivarsha.changelog.qa-estimate-scene.\(state)", &token, .main
          ) { _ in
            continuation.yield(inactive)
          }
          return token
        }
        continuation.onTermination = { _ in
          for token in tokens { notify_cancel(token) }
        }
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
