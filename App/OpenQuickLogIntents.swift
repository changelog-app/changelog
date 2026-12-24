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

    func canOpen(
      _ store: QuickLogStore, _ account: AccountHolder, _ sheet: QuickLogSheet?
    ) -> Bool {
      guard pending != nil, store.phase == .ready, account.service?.isErasing != true,
        !store.timelinePastPumpPresented, store.confirmedPumpStop == nil,
        store.journal === CareJournal.shared
      else { return false }
      switch sheet {
      case nil, .bottle: return true
      default: return false
      }
    }

    func validatePending() async -> Bool {
      guard let access = pending else { return false }
      let valid = (try? await AppDemoMode.store.perform(access, {})) != nil
      guard pending == access else { return false }
      if !valid { pending = nil }
      return valid
    }
  }
#endif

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
