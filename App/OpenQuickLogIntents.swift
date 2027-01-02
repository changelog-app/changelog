import AppIntents
import Core
import Foundation

#if !WIDGET_EXTENSION
  import Observation

  @MainActor
  @Observable
  final class LogSheetRequest {
    enum Sheet { case bottle, pump }

    static let shared = LogSheetRequest()
    var pending: DemoModeStore.Access?
    private(set) var sheet = Sheet.bottle

    func open(_ sheet: Sheet, access: DemoModeStore.Access) {
      AppReports.shared.use(.widget)
      self.sheet = sheet
      pending = access
      // Cold launch can precede the Today tab's notification subscription.
      NotificationCenter.default.post(name: OpenTodayForTimerIntent.notification, object: nil)
    }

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

  @MainActor
  func perform() async throws -> some IntentResult & OpensIntent {
    if try await save() { return .result() }
    guard systemContext.currentMode.canContinueInForeground else {
      throw CocoaError(.featureUnsupported)
    }
    let result: IntentResultContainer<Never, Never, Never, Never> =
      .result(opensIntent: OpenBottleSheetIntent())
    return result
  }

  @MainActor
  private func save() async throws -> Bool {
    #if WIDGET_EXTENSION
      throw CocoaError(.fileWriteNoPermission)
    #else
      try await save(env: .fromWidget()) { try CareWidgetFile.selection()?.mode }
    #endif
  }

  #if !WIDGET_EXTENSION
    /// Only a readable journal without a usable bottle should open the entry sheet.
    @MainActor
    func save(
      env: ShortcutEnvironment, mode: () throws -> CareWidgetFile.Mode?
    ) async throws -> Bool {
      let failure = CareIntentError(message: "Couldn't save. Open Changelog to check.")
      let access = try await env.realAccess()
      guard (try? mode()) == .real else { throw failure }
      let store = try await env.enrolledStore(access)
      let author = store?.localAuthor
      let publisher = env.publisher
      guard (try? mode()) == .real else { throw failure }
      let result: CommitResult?
      do {
        result = try await env.withJournal(access) { journal in
          let timeline = try Timeline(events: journal.load())
          for entry in timeline.entries {
            guard case .bottle(_, let amount?, let milk) = entry.value, amount.value > 0 else {
              continue
            }
            let event = CareEvent(kind: .bottle(amount: amount, milk: milk), by: author)
            return try CareLog.commitVerified(
              event, journal: journal, publisher: publisher.confirming(.bottle)
            ).result
          }
          return nil
        }
      } catch let error as CareIntentError {
        throw error
      } catch {
        if CareLog.needsFirstUnlock(error, protectedDataAvailable: env.protectedDataAvailable()) {
          throw CareIntentError(message: ShortcutEnvironment.unlockReply)
        }
        throw failure
      }
      guard let result else {
        try await env.check(access)
        return false
      }
      guard result == .saved else { throw failure }
      try await env.finishSave(store, access: access)
      return true
    }
  #endif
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
        LogSheetRequest.shared.open(.bottle, access: access)
      }
    #endif
    return .result()
  }
}

struct OpenPumpSheetIntent: AppIntent {
  static let title: LocalizedStringResource = "Open pump sheet"
  static let supportedModes: IntentModes = .foreground(.immediate)
  static let isDiscoverable = false

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @MainActor
  func perform() async throws -> some IntentResult {
    #if !WIDGET_EXTENSION
      if let access = try? await AppDemoMode.realAccess() {
        LogSheetRequest.shared.open(.pump, access: access)
      }
    #endif
    return .result()
  }
}
