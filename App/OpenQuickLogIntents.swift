import AppIntents
import Core
import Foundation

#if !WIDGET_EXTENSION
  import Observation

  @MainActor
  @Observable
  final class BottleSheetRequest {
    static let shared = BottleSheetRequest()
    var pending: DemoModeStore.Access?

    func candidate(whenReady ready: Bool) -> DemoModeStore.Access? {
      ready ? pending : nil
    }

    func take(
      _ candidate: DemoModeStore.Access?, modeStore: DemoModeStore = AppDemoMode.store
    ) async -> Bool {
      guard let candidate, candidate == pending, !Task.isCancelled else { return false }
      let valid =
        candidate.demoID == nil ? (try? await modeStore.perform(candidate, {})) != nil : false
      guard pending == candidate, !Task.isCancelled else { return false }
      pending = nil
      return valid
    }
  }
#endif

struct LogLastBottleIntent: AppIntent {
  static let title: LocalizedStringResource = "Log bottle"
  static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
  static let isDiscoverable = false

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  func perform() async throws -> some IntentResult & OpensIntent {
    guard systemContext.currentMode.canContinueInForeground else {
      throw CocoaError(.featureUnsupported)
    }
    return .result(opensIntent: OpenBottleSheetIntent())
  }
}

struct OpenBottleSheetIntent: AppIntent {
  static let title: LocalizedStringResource = "Open bottle sheet"
  static let supportedModes: IntentModes = .foreground(.immediate)
  static let isDiscoverable = false

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @MainActor
  func perform() async throws -> some IntentResult {
    #if !WIDGET_EXTENSION
      if let access = try? await AppDemoMode.realAccess() {
        // Cold launch can precede the Today tab's notification subscription.
        BottleSheetRequest.shared.pending = access
        NotificationCenter.default.post(name: OpenTodayForTimerIntent.notification, object: nil)
      }
    #endif
    return .result()
  }
}
