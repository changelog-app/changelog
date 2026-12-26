import ActivityKit
import AppIntents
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
        switched: { await Self.confirmSwitch(activityID: timer.id) })
      switch outcome {
      case .openToday: return .result(opensIntent: OpenTodayForTimerIntent())
      case .saved: await FeedTimers.drain()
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
    private static func confirmSwitch(activityID: String) async {
      AccessibilityNotification.Announcement("Switched").post()
      await FeedTimers.drain()
      guard let normal = FeedTimers.Timer.activities.first(where: { $0.id == activityID })?.content,
        normal.state.endedAtMs == nil, let staleDate = normal.staleDate, staleDate > .now,
        !Task.isCancelled
      else { return }
      await FeedTimers.enqueue {
        guard UserDefaults.standard.liveActivityEnabled,
          let timer = FeedTimers.Timer.activities.first(where: { $0.id == activityID }),
          timer.activityState == .active,
          timer.content.state == normal.state
        else { return }
        let confirmation = ActivityContent<FeedTimerAttributes.ContentState>(
          state: normal.state, staleDate: .distantPast, relevanceScore: normal.relevanceScore)
        await timer.update(confirmation)
      }.value
      // Never hold the reconciliation queue while the label is visible. Stop
      // must still be able to end this activity before the delay expires.
      try? await Task.sleep(for: confirmation)
      await FeedTimers.enqueue {
        guard let timer = FeedTimers.Timer.activities.first(where: { $0.id == activityID }),
          timer.activityState == .active || timer.activityState == .stale,
          timer.content.state == normal.state
        else { return }
        await timer.update(normal)
      }.value
    }
  }
#endif
