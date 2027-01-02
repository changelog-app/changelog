import ActivityKit
import AppIntents
import Core
import Foundation
import SwiftUI

struct StopFeedTimerIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Stop timer"
  static let isDiscoverable = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
  static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Session") var sessionID: String

  init() {}
  init(sessionID: String) { self.sessionID = sessionID }

  @MainActor
  func perform() async throws -> some IntentResult & OpensIntent {
    #if WIDGET_EXTENSION || CORE_APP_TESTS
      return .result()
    #else
      return await FeedTimerAction.stop.perform(sessionID)
    #endif
  }
}

struct SwitchFeedSideIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Switch side"
  static let isDiscoverable = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
  static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Session") var sessionID: String

  init() {}
  init(sessionID: String) { self.sessionID = sessionID }

  @MainActor
  func perform() async throws -> some IntentResult & OpensIntent {
    #if WIDGET_EXTENSION || CORE_APP_TESTS
      return .result()
    #else
      return await FeedTimerAction.switchSide.perform(sessionID)
    #endif
  }
}

#if !WIDGET_EXTENSION && !CORE_APP_TESTS
  private typealias TimerResult = IntentResultContainer<Never, Never, Never, Never>

  extension FeedTimerAction {
    @MainActor
    fileprivate func perform(_ sessionID: String) async -> TimerResult {
      guard
        let timer = FeedTimers.Timer.activities.first(where: {
          $0.attributes.sessionID.lowercased() == sessionID.lowercased()
            && ($0.activityState == .active || $0.activityState == .stale)
            && $0.content.state.endedAtMs == nil
        })
      else { return .result() }
      let store = PracticePushRuntime.shared.store
      let outcome = await ShortcutEnvironment.live.timerAction(
        self, attributes: timer.attributes, local: store,
        enabled: { UserDefaults.standard.liveActivityEnabled },
        switched: {
          await Self.confirmSwitch(timer.attributes.sessionID, in: store.journal)
        })
      switch outcome {
      case .openToday: return .result(opensIntent: OpenTodayForTimerIntent())
      case .saved:
        // Like the widget's buttons. Only a feed has this one.
        if self == .stop { AppReports.shared.use(.widget) }
        await FeedTimers.drain()
      case .ignored: break
      }
      return .result()
    }

    @MainActor
    private static var confirmation: Duration {
      #if DEBUG && targetEnvironment(simulator)
        // Run 51969516587: a slow runner's Island had not drawn the label when two seconds were over.
        if QAHooks.capturesTimer { return .seconds(6) }
      #endif
      return .seconds(2)
    }

    @MainActor
    private static func confirmSwitch(_ session: String, in journal: Journal) async {
      guard let id = UUID(uuidString: session) else { return }
      AccessibilityNotification.Announcement("Switched").post()
      await FeedTimers.confirmSwitch(id, in: journal) { try? await Task.sleep(for: confirmation) }
    }
  }
#endif
