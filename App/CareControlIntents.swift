import AppIntents
import Foundation

#if !CONTROL_EXTENSION
  import Core
#endif

struct NursingControlIntent: SetValueIntent {
  static let title: LocalizedStringResource = "Nursing"
  static let isDiscoverable = false
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Running") var value: Bool

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = try await saveFeed()
    return .result(dialog: "\(text)")
  }

  @MainActor
  private func saveFeed() async throws -> String {
    #if CONTROL_EXTENSION
      throw CareIntentError(message: "Couldn't save the feed. Open Changelog to check.")
    #else
      return try await reply(env: .live)
    #endif
  }
}

enum DiaperKindOption: String, AppEnum {
  case wet, dirty, mixed

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Diaper kind"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .wet: "Wet", .dirty: "Dirty", .mixed: "Mixed",
  ]
}

struct DiaperControlConfiguration: ControlConfigurationIntent {
  static let title: LocalizedStringResource = "Diaper kind"
  @Parameter(title: "Kind") var kind: DiaperKindOption?

  var action: LogDiaperControlIntent? { kind.map(LogDiaperControlIntent.init(kind:)) }
}

struct LogDiaperControlIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a diaper"
  static let isDiscoverable = false
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Kind") var kind: DiaperKindOption

  init() {}

  init(kind: DiaperKindOption) { self.kind = kind }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = try await saveDiaper()
    return .result(dialog: "\(text)")
  }

  @MainActor
  private func saveDiaper() async throws -> String {
    #if CONTROL_EXTENSION
      throw CareIntentError(message: "Couldn't save the diaper. Open Changelog to check.")
    #else
      return try await reply(env: .live)
    #endif
  }
}

#if !CONTROL_EXTENSION
  extension NursingControlIntent {
    @MainActor
    func reply(env: ShortcutEnvironment) async throws -> String {
      if value {
        return try await env.saveVerified(
          .nursingStart(side: nil), label: "Feed", noun: "feed", includeStartTime: false)
      }

      let summary: Core.Summary
      do {
        summary = Core.Summary(events: try await env.journal.load())
      } catch {
        let locked = CareLog.needsFirstUnlock(
          error, protectedDataAvailable: env.protectedDataAvailable())
        throw CareIntentError(
          message: locked
            ? ShortcutEnvironment.unlockReply : "Couldn't save the feed. Open Changelog to check.")
      }
      guard let start = summary.openNursing else { return "No feed is running." }
      return try await stop(observedID: start.id, env: env)
    }

    @MainActor
    func stop(observedID: UUID, env: ShortcutEnvironment) async throws -> String {
      try await env.saveVerified(.nursingStop(startID: observedID), label: "Feed", noun: "feed")
    }
  }

  extension LogDiaperControlIntent {
    @MainActor
    func reply(env: ShortcutEnvironment) async throws -> String {
      try await env.saveVerified(
        .diaper(kind.diaperKind), label: "\(kind.rawValue.capitalized) diaper", noun: "diaper")
    }
  }
#endif
