import AppIntents
import Core
import Foundation

enum QuickLogAction: String, AppEnum {
  case startNursing, stopNursing, wet, dirty, mixed

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quick log action"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .startNursing: "Start nursing", .stopNursing: "Stop nursing",
    .wet: "Log wet diaper", .dirty: "Log dirty diaper",
    .mixed: "Log mixed diaper",
  ]
}

struct QuickLogIntent: AppIntent {
  static let title: LocalizedStringResource = "Quick log"
  static let isDiscoverable = false
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Action") var action: QuickLogAction

  init() {}

  init(action: QuickLogAction) { self.action = action }

  @MainActor
  func perform() async throws -> some IntentResult {
    try await save()
    return .result()
  }

  @MainActor
  private func save() async throws {
    #if WIDGET_EXTENSION
      throw CocoaError(.fileWriteNoPermission)
    #else
      // Nothing in reports tells that a timer was started.
      let env = action == .startNursing ? ShortcutEnvironment.live : .fromWidget()
      try await save(env: env) { try CareWidgetFile.selection()?.mode }
    #endif
  }

  #if !WIDGET_EXTENSION
    @MainActor
    func save(env: ShortcutEnvironment, mode: () throws -> CareWidgetFile.Mode?) async throws {
      let failure = CareIntentError(message: "Couldn't save. Open Changelog to check.")
      // A stale real button still has to pass the app's mode authority.
      let access = try await env.realAccess()
      guard (try? mode()) == .real else { throw failure }
      let kind: CareEvent.Kind
      switch action {
      case .wet: kind = .diaper(.wet)
      case .dirty: kind = .diaper(.dirty)
      case .mixed: kind = .diaper(.mixed)
      case .startNursing: kind = .nursingStart(side: nil)
      case .stopNursing:
        let timer: NursingTimer
        do {
          timer = try await NursingTimer(env: env, access: access)
        } catch {
          throw CareIntentError(message: NursingTimer.failure(error, env: env))
        }
        guard let start = timer.open, (try? mode()) == .real else { throw failure }
        kind = .nursingStop(startID: start.id)
      }
      let confirmation: QuickLogConfirmation.Action? =
        switch action {
        case .wet: .wet
        case .dirty: .dirty
        case .mixed: .mixed
        default: nil
        }
      switch try await env.commitVerified(kind, access: access, confirming: confirmation) {
      case .saved: return
      case .needsFirstUnlock: throw CareIntentError(message: ShortcutEnvironment.unlockReply)
      default: throw failure
      }
    }
  #endif
}
