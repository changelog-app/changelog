import AppIntents
import Foundation

struct CareIntentError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

enum MilkTypeOption: String, AppEnum {
  case breastMilk, formula

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Milk type"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .breastMilk: "Breast milk", .formula: "Formula",
  ]
}

enum DiaperKindOption: String, AppEnum {
  case wet, dirty, mixed

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Diaper kind"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .wet: "Wet", .dirty: "Dirty", .mixed: "Mixed",
  ]
}

struct LogBottleIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a bottle"
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Amount") var amount: Double?
  @Parameter(title: "Milk type") var milk: MilkTypeOption?

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    do {
      let text = try await reply(env: .fromSiri())
      return .result(dialog: "\(text)")
    } catch let error as CareIntentError where error.message == ShortcutEnvironment.demoReply {
      return .result(dialog: "\(error.message)")
    }
  }
}
